import Foundation
import Observation
import YardletSimulatorHostProtocol

@MainActor
protocol SimulatorToolScreens: AnyObject {
    func attachForTools(_ target: MacSimulatorScreens.Target) async throws -> SimulatorScreen
    func releaseForTools(_ device: SimulatorDeviceIdentity)
    func hostClient(of device: SimulatorDeviceIdentity) -> SimulatorHostClient?
    func androidStream(of device: SimulatorDeviceIdentity) -> (client: AndroidScreenClient, target: AndroidScreenTarget)?
}

@MainActor
protocol SimulatorScreenSubscriber: AnyObject {
    var frameDisplay: SimulatorFrameDisplay { get }
    var screenPixelSize: (width: Int, height: Int)? { get }
}

@MainActor @Observable
final class MacSimulatorScreens: SimulatorToolScreens {
    static let shared = MacSimulatorScreens()

    static let releaseDelay: Duration = .seconds(10)
    static let toolHoldDelay: Duration = .seconds(120)

    struct Target: Equatable {
        var device: SimulatorDeviceIdentity
        var adbSerial: String?
        var toolchain: SimulatorToolchain
    }

    enum Link: Equatable {
        case attaching
        case attached(SimulatorScreen)
        case failed(SimulatorScreenFailure)
    }

    private(set) var links: [SimulatorDeviceIdentity: Link] = [:]

    @ObservationIgnored var onUnsupported: @MainActor (SimulatorToolchain) -> Void = { _ in }
    @ObservationIgnored var onDeviceLetGo: @MainActor (SimulatorDeviceIdentity) -> Void = { _ in }
    @ObservationIgnored var executable = SimulatorHostProcess.bundledExecutable

    @ObservationIgnored private let android: AndroidScreenClient
    @ObservationIgnored private var clients: [String: SimulatorHostClient] = [:]
    @ObservationIgnored private var deviceClients: [SimulatorDeviceIdentity: SimulatorHostClient] = [:]
    @ObservationIgnored private var targets: [SimulatorDeviceIdentity: Target] = [:]
    @ObservationIgnored private var subscribers: [SimulatorDeviceIdentity: [ObjectIdentifier: WeakSubscriber]] = [:]
    @ObservationIgnored private var releases: [SimulatorDeviceIdentity: Task<Void, Never>] = [:]
    @ObservationIgnored private var attaches: [SimulatorDeviceIdentity: Task<Void, Never>] = [:]
    @ObservationIgnored private var toolHolds: [SimulatorDeviceIdentity: Task<Void, Never>] = [:]

    private struct WeakSubscriber {
        weak var subscriber: (any SimulatorScreenSubscriber)?
    }

    init(android: AndroidScreenClient = AndroidScreenClient()) {
        self.android = android
        android.onStreamEnded = { [weak self] target, end in self?.androidStreamEnded(target, end: end) }
        android.onFrameSize = { [weak self] target, width, height in
            self?.androidFrameSize(target, width: width, height: height)
        }
    }

    func link(of device: SimulatorDeviceIdentity) -> Link? { links[device] }

    func show(_ target: Target, in subscriber: any SimulatorScreenSubscriber) {
        let device = target.device
        releases.removeValue(forKey: device)?.cancel()
        subscribers[device, default: [:]][ObjectIdentifier(subscriber)] = WeakSubscriber(subscriber: subscriber)
        if let shown = targets[device], shown != target {
            letGo(device)
        }
        targets[device] = target
        switch links[device] {
        case .attached:
            sendFrames(of: device, to: subscriber)
        case .attaching:
            break
        case .failed, nil:
            attach(target)
        }
    }

    func stopShowing(_ device: SimulatorDeviceIdentity, in subscriber: any SimulatorScreenSubscriber) {
        guard subscribers[device]?.removeValue(forKey: ObjectIdentifier(subscriber)) != nil else { return }
        if let udid = Self.udid(of: device) {
            deviceClients[device]?.stopShowingFrames(of: udid, in: subscriber.frameDisplay)
        } else if let target = androidTarget(device) {
            android.stopShowingFrames(of: target, in: subscriber.frameDisplay)
        }
        subscriber.frameDisplay.clear()
        pruneSubscribers(of: device)
        guard subscribers[device] == nil else { return }
        releases[device] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.releaseDelay)
            guard !Task.isCancelled else { return }
            self?.release(device)
        }
    }

    func retry(_ device: SimulatorDeviceIdentity) {
        guard case .failed = links[device], let target = targets[device] else { return }
        attach(target)
    }

    func touch(_ phase: SimulatorTouchPhase, at point: SimulatorPoint, on device: SimulatorDeviceIdentity) {
        guard isAttached(device) else { return }
        if let udid = Self.udid(of: device) {
            deviceClients[device]?.touch(phase, at: point, on: udid)
        } else if let target = androidTarget(device) {
            android.touch(phase, at: point, on: target)
        }
    }

    func press(_ button: SimulatorButton, on device: SimulatorDeviceIdentity) {
        guard isAttached(device) else { return }
        if let udid = Self.udid(of: device) {
            deviceClients[device]?.press(button, .press, on: udid)
        } else if button == .home {
            pressNavigation(.home, on: device)
        }
    }

    func pressNavigation(_ button: AndroidNavigationButton, on device: SimulatorDeviceIdentity) {
        guard isAttached(device), let target = androidTarget(device) else { return }
        android.press(button, on: target)
    }

    func key(_ usage: SimulatorKeyUsage, _ phase: SimulatorPressPhase, on device: SimulatorDeviceIdentity) {
        guard isAttached(device) else { return }
        if let udid = Self.udid(of: device) {
            deviceClients[device]?.key(usage, phase, on: udid)
        } else if let target = androidTarget(device) {
            android.key(usage, phase, on: target)
        }
    }

    func attachForTools(_ target: Target) async throws -> SimulatorScreen {
        let device = target.device
        holdForTools(device)
        if let shown = targets[device], shown != target { letGo(device) }
        targets[device] = target
        switch links[device] {
        case .attached:
            break
        case .attaching:
            if let attaching = attaches[device] { await attaching.value }
        case .failed, nil:
            attach(target)
            if let attaching = attaches[device] { await attaching.value }
        }
        switch links[device] {
        case let .attached(screen):
            if let android = androidTarget(device) {
                do {
                    try await self.android.holdForTools(android)
                } catch {
                    throw SimulatorDriveError(message: "\(SimulatorScreenFailure.emulatorRefused.toolReason): \(error)")
                }
                if case let .attached(turned) = links[device] { return turned }
                return screen
            }
            guard deviceClients[device] != nil else { break }
            return screen
        case let .failed(failure):
            throw SimulatorDriveError(message: failure.toolReason)
        case .attaching, nil:
            break
        }
        throw SimulatorDriveError(message: SimulatorScreenFailure.lost.toolReason)
    }

    func releaseForTools(_ device: SimulatorDeviceIdentity) {
        guard let hold = toolHolds.removeValue(forKey: device) else { return }
        hold.cancel()
        if let target = androidTarget(device) { android.releaseForTools(target) }
        release(device)
    }

    func hostClient(of device: SimulatorDeviceIdentity) -> SimulatorHostClient? {
        isAttached(device) ? deviceClients[device] : nil
    }

    func androidStream(of device: SimulatorDeviceIdentity) -> (client: AndroidScreenClient, target: AndroidScreenTarget)? {
        guard isAttached(device), let target = androidTarget(device), android.isStreaming(target) else { return nil }
        return (android, target)
    }

    private func holdForTools(_ device: SimulatorDeviceIdentity) {
        releases.removeValue(forKey: device)?.cancel()
        toolHolds[device]?.cancel()
        toolHolds[device] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.toolHoldDelay)
            guard !Task.isCancelled else { return }
            self?.releaseForTools(device)
        }
    }

    func endAll() {
        for task in releases.values { task.cancel() }
        for task in attaches.values { task.cancel() }
        for task in toolHolds.values { task.cancel() }
        releases = [:]
        attaches = [:]
        toolHolds = [:]
        for subscribersOfDevice in subscribers.values {
            for entry in subscribersOfDevice.values { entry.subscriber?.frameDisplay.clear() }
        }
        subscribers = [:]
        for client in clients.values { client.terminate() }
        clients = [:]
        deviceClients = [:]
        android.stopAll()
        targets = [:]
        links = [:]
    }

#if DEBUG
    func attachWithoutHelper(_ device: SimulatorDeviceIdentity, screen: SimulatorScreen, toolchain: SimulatorToolchain) {
        targets[device] = Target(device: device, toolchain: toolchain)
        links[device] = .attached(screen)
    }
#endif

    private static func udid(of device: SimulatorDeviceIdentity) -> UUID? {
        device.kind == .iOSSimulator ? UUID(uuidString: device.value) : nil
    }

    private func androidTarget(_ device: SimulatorDeviceIdentity) -> AndroidScreenTarget? {
        targets[device].flatMap {
            AndroidScreenTarget(identity: device, adbSerial: $0.adbSerial, adb: AndroidSDK(toolchain: $0.toolchain).adb)
        }
    }

    private func isAttached(_ device: SimulatorDeviceIdentity) -> Bool {
        if case .attached = links[device] { return true }
        return false
    }

    private func client(for toolchain: SimulatorToolchain) -> SimulatorHostClient {
        if let client = clients[toolchain.directory] { return client }
        let client = SimulatorHostClient(developerDirectory: URL(filePath: toolchain.directory, directoryHint: .isDirectory),
                                         executable: executable)
        client.onEvent = { [weak self] event in self?.receive(event) }
        clients[toolchain.directory] = client
        return client
    }

    private func attach(_ target: Target) {
        let device = target.device
        links[device] = .attaching
        attaches[device]?.cancel()
        if let udid = Self.udid(of: device) {
            let client = client(for: target.toolchain)
            deviceClients[device] = client
            attaches[device] = Task { @MainActor [weak self] in
                do {
                    let screen = try await client.attach(udid)
                    guard let self, !Task.isCancelled, self.deviceClients[device] === client else { return }
                    self.attached(device, screen: screen)
                } catch {
                    guard let self, !Task.isCancelled, self.deviceClients[device] === client else { return }
                    self.attaches[device] = nil
                    if case .unsupportedXcode = error as? SimulatorHostClient.Failure {
                        self.onUnsupported(target.toolchain)
                    }
                    NSLog("Yardlet simulator screen of %@: %@", device.value, String(describing: error))
                    self.links[device] = .failed(SimulatorScreenFailure(error, executable: self.executable))
                }
            }
        } else if let android = androidTarget(device) {
            attaches[device] = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let screen = try await self.android.screen(of: android)
                    guard !Task.isCancelled, self.targets[device] == target else { return }
                    self.attached(device, screen: screen)
                } catch {
                    guard !Task.isCancelled, self.targets[device] == target else { return }
                    self.attaches[device] = nil
                    NSLog("Yardlet emulator screen of %@: %@", device.value, String(describing: error))
                    self.links[device] = .failed(.androidRefused(device))
                }
            }
        } else {
            links[device] = .failed(.androidRefused(device))
        }
    }

    private func attached(_ device: SimulatorDeviceIdentity, screen: SimulatorScreen) {
        attaches[device] = nil
        links[device] = .attached(screen)
        for subscriber in liveSubscribers(of: device) { sendFrames(of: device, to: subscriber) }
    }

    private func sendFrames(of device: SimulatorDeviceIdentity, to subscriber: any SimulatorScreenSubscriber) {
        guard let size = subscriber.screenPixelSize, size.width > 0, size.height > 0 else { return }
        if let udid = Self.udid(of: device) {
            deviceClients[device]?.showFrames(of: udid, in: subscriber.frameDisplay, pixelWidth: size.width,
                                              pixelHeight: size.height)
        } else if let target = androidTarget(device) {
            android.showFrames(of: target, in: subscriber.frameDisplay, pixelWidth: size.width, pixelHeight: size.height)
        }
    }

    private func release(_ device: SimulatorDeviceIdentity) {
        releases[device] = nil
        pruneSubscribers(of: device)
        guard subscribers[device] == nil, toolHolds[device] == nil else { return }
        letGo(device)
        targets[device] = nil
    }

    private func letGo(_ device: SimulatorDeviceIdentity) {
        attaches.removeValue(forKey: device)?.cancel()
        if let udid = Self.udid(of: device) {
            deviceClients.removeValue(forKey: device)?.detach(udid)
        } else if let target = androidTarget(device) {
            for subscriber in liveSubscribers(of: device) {
                android.stopShowingFrames(of: target, in: subscriber.frameDisplay)
            }
            android.releaseForTools(target)
        }
        links[device] = nil
    }

    private func liveSubscribers(of device: SimulatorDeviceIdentity) -> [any SimulatorScreenSubscriber] {
        (subscribers[device] ?? [:]).values.compactMap(\.subscriber)
    }

    private func pruneSubscribers(of device: SimulatorDeviceIdentity) {
        let live = (subscribers[device] ?? [:]).filter { $0.value.subscriber != nil }
        subscribers[device] = live.isEmpty ? nil : live
    }

    private func receive(_ event: SimulatorHostEvent) {
        switch event {
        case let .screenChanged(udid, screen):
            let device = SimulatorDeviceIdentity.iOSSimulator(udid: udid.uuidString)
            guard isAttached(device) else { return }
            links[device] = .attached(screen)
            for subscriber in liveSubscribers(of: device) { sendFrames(of: device, to: subscriber) }
        case let .detached(udid, reason):
            let device = SimulatorDeviceIdentity.iOSSimulator(udid: udid.uuidString)
            guard links[device] != nil else { return }
            NSLog("Yardlet simulator screen of %@ let go: %@", device.value, reason)
            links[device] = .failed(.lost)
            onDeviceLetGo(device)
        case .commandFailed, .ready, .unsupported, .attached, .deviceFailed, .frame, .screenshot, .accessibilityTree,
             .requestFailed, .diagnosis:
            break
        }
    }

    private func androidStreamEnded(_ target: AndroidScreenTarget, end: AndroidStreamEnd) {
        let device = target.identity
        guard androidTarget(device) == target, links[device] != nil else { return }
        switch end {
        case .serverMissing:
            links[device] = .failed(.emulatorServerMissing)
        case let .couldNotStart(detail):
            NSLog("Yardlet emulator screen of %@: %@", device.value, detail)
            links[device] = .failed(.androidRefused(device))
        case let .ended(detail):
            if let detail { NSLog("Yardlet emulator screen of %@ ended: %@", device.value, detail) }
            links[device] = .failed(.androidLost(device))
        }
        onDeviceLetGo(device)
    }

    private func androidFrameSize(_ target: AndroidScreenTarget, width: Int, height: Int) {
        let device = target.identity
        guard androidTarget(device) == target, case var .attached(screen) = links[device],
              (screen.pixelWidth > screen.pixelHeight) != (width > height) else { return }
        swap(&screen.pixelWidth, &screen.pixelHeight)
        links[device] = .attached(screen)
        for subscriber in liveSubscribers(of: device) { sendFrames(of: device, to: subscriber) }
    }
}

enum SimulatorScreenFailure: Equatable {
    case helperMissing
    case helperDidNotStart
    case helperEnded
    case deviceRefused
    case lost
    case emulatorServerMissing
    case emulatorRefused
    case emulatorLost
    case androidDeviceRefused
    case androidDeviceLost

    static func androidRefused(_ device: SimulatorDeviceIdentity) -> Self {
        device.kind.isPhysical ? .androidDeviceRefused : .emulatorRefused
    }

    static func androidLost(_ device: SimulatorDeviceIdentity) -> Self {
        device.kind.isPhysical ? .androidDeviceLost : .emulatorLost
    }

    init(_ error: any Error, executable: URL) {
        guard FileManager.default.isExecutableFile(atPath: executable.path(percentEncoded: false)) else {
            self = .helperMissing
            return
        }
        switch error as? SimulatorHostClient.Failure {
        case .helperEnded?: self = .helperEnded
        case .device?: self = .deviceRefused
        case .request?: self = .lost
        case .unsupportedXcode?, nil: self = .helperDidNotStart
        }
    }

    var message: String {
        switch self {
        case .helperMissing: L10n.string("Yardlet's simulator helper is missing. Reinstall Yardlet to use simulators.")
        case .helperDidNotStart: L10n.string("Yardlet's simulator helper couldn't start.")
        case .helperEnded: L10n.string("Yardlet's simulator helper stopped.")
        case .deviceRefused: L10n.string("Yardlet couldn't connect to this simulator.")
        case .lost: L10n.string("The connection to this simulator ended.")
        case .emulatorServerMissing:
            L10n.string("Yardlet's Android screen server is missing. Reinstall Yardlet to use Android emulators.")
        case .emulatorRefused: L10n.string("Yardlet couldn't connect to this emulator.")
        case .emulatorLost: L10n.string("The connection to this emulator ended.")
        case .androidDeviceRefused: L10n.string("Yardlet couldn't connect to this device.")
        case .androidDeviceLost: L10n.string("The connection to this device ended.")
        }
    }

    var canTryAgain: Bool { self != .helperMissing && self != .emulatorServerMissing }

    var toolReason: String {
        switch self {
        case .helperMissing: "Yardlet's simulator helper is missing from the app; reinstalling Yardlet restores it"
        case .helperDidNotStart: "Yardlet's simulator helper couldn't start"
        case .helperEnded: "Yardlet's simulator helper stopped"
        case .deviceRefused: "the simulator did not let Yardlet's helper connect to it"
        case .lost: "the connection to the simulator ended"
        case .emulatorServerMissing: "Yardlet's scrcpy server is missing from the app; reinstalling Yardlet restores it"
        case .emulatorRefused: "Yardlet couldn't connect to the emulator"
        case .emulatorLost: "the connection to the emulator ended"
        case .androidDeviceRefused: "Yardlet couldn't connect to the device"
        case .androidDeviceLost: "the connection to the device ended"
        }
    }
}
