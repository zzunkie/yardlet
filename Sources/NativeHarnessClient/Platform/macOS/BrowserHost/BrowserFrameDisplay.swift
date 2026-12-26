import Foundation
import IOSurface
import QuartzCore
import YardletSurfacePort

final class BrowserFrameDisplay: @unchecked Sendable {
    private let lock = NSLock()
    private let layer: CALayer
    private let sizesLayer: Bool
    private var scale: CGFloat = 2
    private var shownSequence: UInt64 = 0
    private var surface: IOSurfaceRef?
    private var observer: (@Sendable (BrowserFrame, Double) -> Void)?

    init(layer: CALayer, sizesLayer: Bool = true) {
        self.layer = layer
        self.sizesLayer = sizesLayer
    }

    var currentSurface: IOSurfaceRef? { lock.withLock { surface } }

    func setScale(_ scale: CGFloat) {
        lock.withLock {
            self.scale = scale
            layer.contentsScale = scale
        }
    }

    func setObserver(_ observer: (@Sendable (BrowserFrame, Double) -> Void)?) {
        lock.withLock { self.observer = observer }
    }

    func hasShown(_ frame: BrowserFrame) -> Bool {
        lock.withLock { surface != nil && shownSequence >= frame.sequence }
    }

    func prepareForNextTab() {
        lock.withLock { shownSequence = 0 }
    }

    func show(_ frame: BrowserFrame, surface: IOSurfaceRef) {
        let observer: (@Sendable (BrowserFrame, Double) -> Void)? = lock.withLock {
            guard frame.sequence > shownSequence || self.surface == nil else { return nil }
            shownSequence = frame.sequence
            self.surface = surface
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = surface
            if sizesLayer {
                layer.frame = CGRect(x: 0, y: 0, width: CGFloat(frame.pixelWidth) / scale,
                                     height: CGFloat(frame.pixelHeight) / scale)
            }
            CATransaction.commit()
            return self.observer
        }
        let latency = Double(DispatchTime.now().uptimeNanoseconds &- frame.paintedAt) / 1_000_000
        observer?(frame, latency)
    }

    func clear() {
        lock.withLock {
            surface = nil
            shownSequence = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = nil
            CATransaction.commit()
        }
    }
}

final class BrowserFrameRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var displays: [BrowserTabID: BrowserFrameDisplay] = [:]
    private var previews: [BrowserTabID: BrowserFrameDisplay] = [:]
    private var latest: [BrowserTabID: (frame: BrowserFrame, surface: IOSurfaceRef)] = [:]

    func route(_ frame: BrowserFrame, surface: IOSurfaceRef, of tab: BrowserTabID) {
        let (display, preview) = lock.withLock { () -> (BrowserFrameDisplay?, BrowserFrameDisplay?) in
            latest[tab] = (frame, surface)
            return (displays[tab], previews[tab])
        }
        display?.show(frame, surface: surface)
        preview?.show(frame, surface: surface)
    }

    func latestFrame(of tab: BrowserTabID) -> (BrowserFrame, IOSurfaceRef)? {
        lock.withLock { latest[tab].map { ($0.frame, $0.surface) } }
    }

    func forgetLatestFrame(of tab: BrowserTabID) {
        lock.withLock { latest[tab] = nil }
    }

    func setPreview(_ display: BrowserFrameDisplay, for tab: BrowserTabID) {
        lock.withLock { previews[tab] = display }
    }

    func removePreview(_ display: BrowserFrameDisplay, for tab: BrowserTabID) {
        lock.withLock { if previews[tab] === display { previews[tab] = nil } }
    }

    func set(_ display: BrowserFrameDisplay, for tab: BrowserTabID) {
        lock.withLock { displays[tab] = display }
    }

    func remove(_ display: BrowserFrameDisplay, for tab: BrowserTabID) {
        lock.withLock { if displays[tab] === display { displays[tab] = nil } }
    }

    func removeAll() {
        lock.withLock {
            displays.removeAll()
            previews.removeAll()
            latest.removeAll()
        }
    }

    func display(for tab: BrowserTabID) -> BrowserFrameDisplay? {
        lock.withLock { displays[tab] }
    }
}

final class BrowserSurfaceReceiver: @unchecked Sendable {
    private let lock = NSLock()
    private let port: mach_port_t
    private let token: [UInt8]
    private var hostProcessID: Int32 = 0
    private var cache = BrowserFrameSurfaceCache<IOSurfaceRef>()
    private var isClosed = false
    private var rejected = 0

    init(port: mach_port_t, token: [UInt8]) {
        self.port = port
        self.token = token
    }

    var rejectedMessages: Int { lock.withLock { rejected } }
    var count: Int { lock.withLock { cache.count } }

    func setHostProcessID(_ processID: Int32) {
        lock.withLock { hostProcessID = processID }
    }

    func surface(for id: UInt64) -> IOSurfaceRef? {
        lock.withLock {
            if let surface = cache.surface(for: id) { return surface }
            guard !isClosed else { return nil }
            var remainingMessages = 16
            while remainingMessages > 0 {
                remainingMessages -= 1
                var received: UInt32 = 0
                var refused: UInt32 = 0
                let message = token.withUnsafeBufferPointer { tokenBytes in
                    yardlet_surface_port_receive(port, 0, hostProcessID, tokenBytes.baseAddress!, &received, &refused)
                }
                rejected += Int(refused)
                guard let message else { break }
                cache.store(message.takeRetainedValue(), token: UInt64(received))
                if UInt64(received) == id { break }
            }
            return cache.surface(for: id)
        }
    }

    func surface(for frame: BrowserFrame, tab: BrowserTabID) -> IOSurfaceRef? {
        guard let surface = surface(for: frame.surface) else { return nil }
        lock.withLock { cache.noteFrame(frame, tab: tab) }
        return surface
    }

    func evict(tab: BrowserTabID, layer: BrowserFrameLayer? = nil) {
        lock.withLock { cache.evict(tab: tab, layer: layer) }
    }

    func close() {
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            cache.removeAll()
            yardlet_surface_port_destroy(port)
        }
    }
}

final class BrowserMainThreadEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [BrowserHostEvent] = []
    private var isScheduled = false
    private let decoding = DispatchQueue(label: "yardlet.browser-host.devtools-decoding", qos: .userInitiated)
    private let deliver: @MainActor ([BrowserHostEvent]) -> Void

    init(deliver: @escaping @MainActor ([BrowserHostEvent]) -> Void) {
        self.deliver = deliver
    }

    func decodeAndEnqueue(_ events: [BrowserHostEvent]) {
        guard !events.isEmpty else { return }
        decoding.async { self.enqueue(events.map(\.withDecodedDevToolsMessage)) }
    }

    func enqueue(_ events: [BrowserHostEvent]) {
        guard !events.isEmpty else { return }
        let schedule: Bool = lock.withLock {
            for event in events {
                if case .frame(let tab, let frame) = event, frame.layer == .view {
                    pending.removeAll {
                        if case .frame(tab, let earlier) = $0 { earlier.layer == .view } else { false }
                    }
                }
                pending.append(event)
            }
            defer { isScheduled = true }
            return !isScheduled
        }
        guard schedule else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.drain() } }
    }

    @MainActor private func drain() {
        let events: [BrowserHostEvent] = lock.withLock {
            isScheduled = false
            defer { pending.removeAll() }
            return pending
        }
        deliver(events)
    }
}
