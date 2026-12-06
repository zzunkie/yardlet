import Foundation
import IOSurface
import QuartzCore
import YardletSimulatorHostProtocol
import YardletSurfacePort

final class SimulatorFrameDisplay: @unchecked Sendable {
    private let lock = NSLock()
    private let layer: CALayer
    private var shownAt: UInt64 = 0
    private var surface: IOSurfaceRef?
    private var frame: SimulatorFrame?
    private var observer: (@Sendable (SimulatorFrame) -> Void)?

    init(layer: CALayer) {
        self.layer = layer
    }

    var current: (frame: SimulatorFrame, surface: IOSurfaceRef)? {
        lock.withLock { frame.flatMap { frame in surface.map { (frame, $0) } } }
    }

    func setObserver(_ observer: (@Sendable (SimulatorFrame) -> Void)?) {
        lock.withLock { self.observer = observer }
    }

    func show(_ frame: SimulatorFrame, surface: IOSurfaceRef) {
        let observer: (@Sendable (SimulatorFrame) -> Void)? = lock.withLock {
            guard frame.drawnAt > shownAt || self.surface == nil else { return nil }
            shownAt = frame.drawnAt
            self.surface = surface
            self.frame = frame
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = surface
            CATransaction.commit()
            return self.observer
        }
        observer?(frame)
    }

    func clear() {
        lock.withLock {
            surface = nil
            frame = nil
            shownAt = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = nil
            CATransaction.commit()
        }
    }
}

final class SimulatorFrameRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var displays: [UUID: [SimulatorFrameDisplay]] = [:]
    private var latest: [UUID: (frame: SimulatorFrame, surface: IOSurfaceRef)] = [:]

    func route(_ frame: SimulatorFrame, surface: IOSurfaceRef) {
        let shown = lock.withLock { () -> [SimulatorFrameDisplay] in
            latest[frame.device] = (frame, surface)
            return displays[frame.device] ?? []
        }
        for display in shown { display.show(frame, surface: surface) }
    }

    func add(_ display: SimulatorFrameDisplay, for device: UUID) {
        let frame = lock.withLock { () -> (frame: SimulatorFrame, surface: IOSurfaceRef)? in
            if !(displays[device] ?? []).contains(where: { $0 === display }) { displays[device, default: []].append(display) }
            return latest[device]
        }
        if let frame { display.show(frame.frame, surface: frame.surface) }
    }

    func remove(_ display: SimulatorFrameDisplay, for device: UUID) {
        lock.withLock {
            displays[device]?.removeAll { $0 === display }
            if displays[device]?.isEmpty == true { displays[device] = nil }
        }
    }

    func forgetLatestFrame(of device: UUID) {
        lock.withLock { latest[device] = nil }
    }

    func removeAll() {
        lock.withLock {
            displays.removeAll()
            latest.removeAll()
        }
    }
}

final class SimulatorSurfaceReceiver: @unchecked Sendable {
    private let lock = NSLock()
    private let port: mach_port_t
    private let token: [UInt8]
    private var hostProcessID: Int32 = 0
    private var surfaces: [UInt32: (device: UUID, pool: UInt64, surface: IOSurfaceRef)] = [:]
    private var early: [UInt32: IOSurfaceRef] = [:]
    private var pools: [UUID: UInt64] = [:]
    private var isClosed = false
    private var rejected = 0

    init(port: mach_port_t, token: [UInt8]) {
        self.port = port
        self.token = token
    }

    var rejectedMessages: Int { lock.withLock { rejected } }
    var count: Int { lock.withLock { surfaces.count } }

    func setHostProcessID(_ processID: Int32) {
        lock.withLock { hostProcessID = processID }
    }

    func surface(for frame: SimulatorFrame) -> IOSurfaceRef? {
        lock.withLock {
            guard !isClosed else { return nil }
            if let pool = pools[frame.device], pool < frame.pool {
                surfaces = surfaces.filter { $0.value.device != frame.device || $0.value.pool >= frame.pool }
            }
            pools[frame.device] = max(pools[frame.device] ?? 0, frame.pool)
            if frame.fresh {
                guard let surface = early.removeValue(forKey: frame.surface) ?? receive(frame.surface) else { return nil }
                surfaces[frame.surface] = (frame.device, frame.pool, surface)
                return surface
            }
            return surfaces[frame.surface]?.surface
        }
    }

    private func receive(_ id: UInt32) -> IOSurfaceRef? {
        for _ in 0..<16 {
            var received: UInt32 = 0
            var refused: UInt32 = 0
            let message = token.withUnsafeBufferPointer { bytes in
                yardlet_surface_port_receive(port, 0, hostProcessID, bytes.baseAddress!, &received, &refused)
            }
            rejected += Int(refused)
            guard let surface = message?.takeRetainedValue() else { return nil }
            if received == id { return surface }
            if early.count >= 16 { early.removeAll() }
            early[received] = surface
        }
        return nil
    }

    func forget(device: UUID) {
        lock.withLock {
            surfaces = surfaces.filter { $0.value.device != device }
            pools[device] = nil
        }
    }

    func close() {
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            surfaces.removeAll()
            early.removeAll()
            yardlet_surface_port_destroy(port)
        }
    }
}
