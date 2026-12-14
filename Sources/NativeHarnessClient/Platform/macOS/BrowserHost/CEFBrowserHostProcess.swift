import AppKit
import Darwin
import Foundation
import IOSurface
import YardletSurfacePort

struct BrowserHostPaths: Sendable {
    let root: URL
    var profile: URL { root.appending(path: "Default", directoryHint: .isDirectory) }
    var home: URL { root.appending(path: "Home", directoryHint: .isDirectory) }
    var log: URL { root.appending(path: "Logs/host.log") }
    let downloads: URL

    static func standard(fileManager: FileManager = .default) -> BrowserHostPaths {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        let downloads = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appending(path: "Downloads")
        return BrowserHostPaths(
            root: support.appending(path: "\(YardletProduct.applicationSupportDirectoryName)/Browser", directoryHint: .isDirectory),
            downloads: downloads
        )
    }

    static func makeDirectory(_ directory: URL) throws -> String {
        let path = directory.path(percentEncoded: false)
        func failure(_ reason: String, _ underlying: (any Error)? = nil) -> CocoaError {
            var info: [String: Any] = [NSLocalizedDescriptionKey: "The browser's folder \(path) could not be created: \(reason)",
                                       NSFilePathErrorKey: path]
            info[NSUnderlyingErrorKey] = underlying
            return CocoaError(.fileWriteUnknown, userInfo: info)
        }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            throw failure(error.localizedDescription, error)
        }
        guard let resolved = realpath(path, nil) else { throw failure(String(cString: strerror(errno))) }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

@MainActor
final class CEFBrowserHostProcess: BrowserHostConnection {
    nonisolated static var executableURL: URL {
        Bundle.main.bundleURL.appending(
            path: "Contents/Frameworks/Yardlet Browser Host.app/Contents/MacOS/Yardlet Browser Host"
        )
    }

    nonisolated static let isAvailable = FileManager.default.isExecutableFile(
        atPath: executableURL.path(percentEncoded: false))

    var eventHandler: ((BrowserHostEvent) -> Void)?
    private(set) var processIdentifier: Int32 = 0
    var rejectedSurfaceMessages: Int { surfaces.rejectedMessages }
    let frameRouter = BrowserFrameRouter()

    private let process = Process()
    private let input: FileHandle
    private let token: [UInt8]
    private let portName: String
    private let surfaces: BrowserSurfaceReceiver
    private var didTerminate = false
    private let exited = DispatchSemaphore(value: 0)

    init(paths: BrowserHostPaths) throws {
        let root = try BrowserHostPaths.makeDirectory(paths.root)
        let profile = try BrowserHostPaths.makeDirectory(paths.profile)
        let home = try BrowserHostPaths.makeDirectory(paths.home)
        _ = try BrowserHostPaths.makeDirectory(paths.log.deletingLastPathComponent())

        var generator = SystemRandomNumberGenerator()
        token = (0..<Int(YardletSurfaceTokenLength)).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let nonce = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
        let bundle = Bundle.main.bundleIdentifier ?? YardletProduct.bundleIdentifier
        portName = "\(bundle).browser-host.\(getpid()).\(nonce)"
        var port: mach_port_t = 0
        let checkIn = yardlet_surface_port_check_in(portName, &port)
        guard checkIn == KERN_SUCCESS else {
            throw CocoaError(.featureUnsupported, userInfo: [
                NSLocalizedDescriptionKey: "Mach bootstrap check-in failed (\(checkIn))"
            ])
        }
        surfaces = BrowserSurfaceReceiver(port: port, token: token)

        var descriptors = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let reader = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
        input = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        defer { try? reader.close() }
        guard fcntl(reader.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(input.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let events = Pipe()
        process.executableURL = Self.executableURL
        let browserLocale = L10n.cefBrowserLocale()
        process.arguments = [
            "--root-cache", root,
            "--profile", profile,
            "--downloads", paths.downloads.path(percentEncoded: false),
            "--locale", browserLocale.locale,
            "--accept-languages", browserLocale.acceptLanguages
        ]
#if DEBUG
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-browser-check=") }) {
            let directory = String(argument.dropFirst("--ui-fixture-browser-check=".count))
            process.arguments! += ["--accessibility-record", directory + "/accessibility-raw"]
        }
        if let limit = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-browser-limit=") }) {
            process.arguments! += ["--browser-limit", String(limit.dropFirst("--ui-fixture-browser-limit=".count))]
        }
        if let steps = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-browser-unpainted-shows=") }) {
            process.arguments! += ["--unpainted-shows", String(steps.dropFirst("--ui-fixture-browser-unpainted-shows=".count))]
        }
#endif
        var environment = ProcessInfo.processInfo.environment
        environment["YARDLET_BROWSER_HOST_PORT"] = portName
        environment["YARDLET_BROWSER_HOST_TOKEN"] = token.map { String(format: "%02x", $0) }.joined()
        environment["CFFIXED_USER_HOME"] = home
        process.environment = environment
        process.standardInput = reader
        process.standardOutput = events
        process.standardError = Self.logHandle(at: paths.log) ?? FileHandle.nullDevice
        let eventDecoder = EventDecoder()
        let surfaces = surfaces
        let router = frameRouter
        let mainThreadEvents = BrowserMainThreadEvents { [weak self] events in self?.receive(events) }
        events.fileHandleForReading.readChunks { [weak self] data in
            do {
                let events = try eventDecoder.decode(data)
                for event in events {
                    switch event {
                    case .frame(let tab, let frame):
                        guard let surface = surfaces.surface(for: frame, tab: tab), frame.layer == .view else { continue }
                        router.route(frame, surface: surface, of: tab)
                    case .hidden(let tab), .closed(let tab), .browserReleased(let tab):
                        surfaces.evict(tab: tab)
                        router.forgetLatestFrame(of: tab)
                    case .address(let tab, _), .newDocument(let tab, _):
                        router.forgetLatestFrame(of: tab)
                    case .popup(let tab, nil):
                        surfaces.evict(tab: tab, layer: .popup)
                    default:
                        break
                    }
                }
                mainThreadEvents.enqueue(events)
            } catch {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.process.terminate() } }
            }
        }
        let exited = exited
        process.terminationHandler = { [weak self] process in
            let reason = process.terminationReason == .uncaughtSignal
                ? "signal \(process.terminationStatus)"
                : "exit status \(process.terminationStatus)"
            exited.signal()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hostExited(reason: reason) } }
        }
        do {
            try process.run()
        } catch {
            surfaces.close()
            throw error
        }
        processIdentifier = process.processIdentifier
        surfaces.setHostProcessID(processIdentifier)
    }

    private static func logHandle(at url: URL) -> FileHandle? {
        let path = url.path(percentEncoded: false)
        let fileManager = FileManager.default
        if let size = (try? fileManager.attributesOfItem(atPath: path))?[.size] as? Int, size > 4_000_000 {
            try? fileManager.removeItem(atPath: path)
        }
        if !fileManager.fileExists(atPath: path) { fileManager.createFile(atPath: path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        _ = try? handle.seekToEnd()
        return handle
    }

#if DEBUG
    var portNameForQA: String? { portName }
    var tokenForQA: [UInt8] { token }
#endif

    func send(_ command: BrowserHostCommand) {
        guard !didTerminate, let data = try? BrowserHostFraming.frame(command) else { return }
        do {
            try input.write(contentsOf: data)
        } catch {
            process.terminate()
        }
    }

    func terminate() {
        guard process.isRunning else { return }
        Darwin.kill(process.processIdentifier, SIGKILL)
    }

    func waitUntilExit(timeout: Duration) -> Bool {
        guard process.isRunning else { return true }
        let (seconds, attoseconds) = timeout.components
        return exited.wait(timeout: .now() + Double(seconds) + Double(attoseconds) / 1e18) == .success
    }

    func kill() {
        guard process.isRunning else { return }
        Darwin.kill(process.processIdentifier, SIGKILL)
    }

    nonisolated func surface(for token: UInt64) -> IOSurfaceRef? {
        surfaces.surface(for: token)
    }

    nonisolated var cachedSurfaceCount: Int { surfaces.count }

    private func receive(_ events: [BrowserHostEvent]) {
        for event in events { eventHandler?(event) }
    }

    private final class EventDecoder: @unchecked Sendable {
        private var reader = BrowserHostFrameReader()
        private let decoder = JSONDecoder()

        func decode(_ data: Data) throws -> [BrowserHostEvent] {
            try reader.append(data).compactMap { try? decoder.decode(BrowserHostEvent.self, from: $0) }
        }
    }

    private func hostExited(reason: String) {
        guard !didTerminate else { return }
        didTerminate = true
        frameRouter.removeAll()
        surfaces.close()
        try? input.close()
        eventHandler?(.terminated(reason: reason))
    }
}

@MainActor
final class LaunchServicesApps: BrowserExternalApps {
    func appName(for url: URL) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url),
              app.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else { return nil }
        let name = FileManager.default.displayName(atPath: app.path(percentEncoded: false))
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    func open(_ url: URL) {
        guard !QABackground.isOn else {
            NSLog("Yardlet QA: not opening another app for %@:", url.scheme ?? "?")
            return
        }
        NSWorkspace.shared.open(url)
    }
}

@MainActor
final class MacBrowserHost: NativeSurfaceResource {
    static let shared = MacBrowserHost()

    nonisolated static var isAvailable: Bool { CEFBrowserHostProcess.isAvailable }

    private(set) lazy var client: BrowserHostClient = {
        let client = BrowserHostClient(idleGrace: Self.idleGrace, agentVisibleWindow: Self.agentVisibleWindow) { [unowned self] in
            try self.launchProcess()
        }
        client.onAgentActivity = { session, tab in BrowserAgentUse.shared.noteUse(session: session, tab: tab) }
        client.onTabClosed = { tab in BrowserAgentUse.shared.tabClosed(tab) }
        client.profileForSession = { [unowned self] in self.profiles.profile(for: $0) }
        client.openingProfileForSession = { [unowned self] in self.profiles.opening(for: $0) }
        client.profileSummary = { [unowned self] in self.profiles.summary(for: $0) }
        client.onHostEnded = { [unowned self] in
            self.removeUnusedProfiles()
            self.pruneIdleCaches()
        }
        client.onSessionClosed = { [unowned self] in
            self.removeProfileOnceLetGo(of: $0)
            self.profiles.forgetChoice(of: $0)
        }
        client.externalApps = LaunchServicesApps()
        client.addressHistory = addressHistory
        client.onChromiumWindowsChange = { [unowned self] in self.chromiumWindows.present() }
        client.carriesFilledValue = { MacAgentToolService.ifPrepared?.broker.carriesVaultValue($0) ?? false }
        followMemorySaver(client)
        return client
    }()
    private var memoryPressureSource: (any DispatchSourceMemoryPressure)?
    private var memorySaverObserver: (any NSObjectProtocol)?

    private func followMemorySaver(_ client: BrowserHostClient) {
        client.isMemoryCritical = { MacConditionReader.memoryPressure() == .critical }
#if DEBUG
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-browser-memory-saver=") }),
           let seconds = Double(argument.dropFirst("--ui-fixture-browser-memory-saver=".count)) {
            let time = Duration.milliseconds(Int(seconds * 1000))
            client.memorySaverTiming = BrowserMemorySaver.Timing(
                hiddenBeforeDiscard: time, urgentInterval: .seconds(1), urgentProtection: time, unseenAgentTabIdle: time,
                sweepInterval: .seconds(1), retryAfter: .seconds(2))
        }
#endif
        client.memorySaverLevel = MemorySaverPreference.level()
        client.isMemorySaverOn = MemorySaverPreference.isOn()
        client.mutesAgentTabs = BrowserAgentMutePreference.isOn()
        memorySaverObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak client] _ in
            guard let client else { return }
            Task { @MainActor in
                client.memorySaverLevel = MemorySaverPreference.level()
                client.isMemorySaverOn = MemorySaverPreference.isOn()
                client.mutesAgentTabs = BrowserAgentMutePreference.isOn()
            }
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)
        source.setEventHandler { [weak client] in MainActor.assumeIsolated { client?.memoryBecameCritical() } }
        source.resume()
        memoryPressureSource = source
    }
    private(set) lazy var chromiumWindows: ChromiumWindowPresenter = {
        let presenter = ChromiumWindowPresenter()
        presenter.windows = { [unowned self] in self.client.chromiumWindows }
        presenter.send = { [weak self] in self?.process?.send($0) }
        presenter.hostProcessID = { [weak self] in self?.process?.processIdentifier }
        return presenter
    }()
    private(set) lazy var profiles = BrowserTaskProfiles(root: paths.root)
    private(set) lazy var signInLog = BrowserSignInLog(file: paths.log.deletingLastPathComponent().appending(path: "sign-ins.log"))

    func takeOwnProfile(for session: UUID, site: String, how: String) -> Bool {
        guard profiles.takeOwnProfile(for: session) else { return false }
        signInLog.write("\(site): task \(session.uuidString.prefix(8)) took a profile of its own for its agent (\(how))")
        client.reopenTabs(forSession: session, cause: .ownProfile)
        return true
    }

    func chooseProfile(_ choice: BrowserTaskProfiles.Choice, for session: UUID) {
        let before = profiles.folderName(of: profiles.profile(for: session))
        guard profiles.choose(choice, for: session) else { return }
        if choice == .isolated {
            signInLog.write("task \(session.uuidString.prefix(8)) took a profile of its own (chosen by the person)")
        }
        client.reopenTabs(forSession: session, cause: .profileChanged)
        if let before, before.hasPrefix(BrowserTaskProfiles.folderPrefix) { removeOnceLetGo(of: [before]) }
    }

    func removeNamedProfile(_ id: BrowserTaskProfiles.NamedProfile.ID) {
        for session in profiles.removeNamedProfile(id) { client.reopenTabs(forSession: session, cause: .profileChanged) }
        if client.isHostRunning {
            removeOnceLetGo(of: [BrowserTaskProfiles.namedFolderPrefix + id.uuidString])
        } else {
            removeUnusedProfiles()
        }
    }
    private(set) lazy var addressHistory = BrowserAddressHistory(file: paths.root.appending(path: "AddressHistory.json"))
    var searchSuggest = BrowserSearchSuggestService()
    var keptTasks: (@MainActor () -> Set<UUID>?)?
    private var leaving: Set<String> = []
    private var leavingChecks: Task<Void, Never>?
    private static let leavingCheckDelays: [Duration] = [.seconds(10), .seconds(60), .seconds(300), .seconds(1800)]

    @discardableResult
    func removeUnusedProfiles() -> Task<Void, Never>? {
        guard let kept = keptTasks?() else { return nil }
        guard client.isHostRunning else {
            profiles.removeFolders(keeping: kept)
            return nil
        }
        let unused = profiles.unusedFolders(keeping: kept)
        guard !unused.isEmpty, let host = process?.processIdentifier else { return nil }
        let folders = Dictionary(uniqueKeysWithValues: unused.map { ($0, profiles.folder(named: $0)) })
        return Task { [weak self] in
            let open = await Task.detached(priority: .utility) {
                BrowserProfileFolderUse.keys(of: folders, openInTreeOf: host)
            }.value
            guard let self, self.client.isHostRunning, self.process?.processIdentifier == host,
                  let kept = self.keptTasks?() else { return }
            let still = Set(self.profiles.unusedFolders(keeping: kept))
            self.profiles.removeFolders(unused.filter { still.contains($0) && !open.contains($0) })
        }
    }

    private(set) lazy var cachePruner = BrowserIdleCachePruner(
        profiles: profiles,
        hostState: { [unowned self] in
            .init(running: client.isHostRunning, process: process?.processIdentifier, openings: client.profileOpenings)
        },
        openFolders: { [unowned self] in
            var open: Set<String> = [BrowserTaskProfiles.defaultFolderName]
            for session in client.sessionsWithTabs {
                let profile = profiles.profile(for: session)
                if let name = profiles.folderName(of: profile) { open.insert(name) }
                if let seed = profile?.seedFrom { open.insert(BrowserTaskProfiles.folderPrefix + seed) }
            }
            return open
        },
        foldersInUse: { folders, host in
            await Task.detached(priority: .utility) { BrowserProfileFolderUse.keys(of: folders, openInTreeOf: host) }.value
        }
    )

    @discardableResult
    func pruneIdleCaches() -> Task<Void, Never>? { cachePruner.prune() }

    private var maintenance: Task<Void, Never>?
    private static let maintenanceInterval: Duration = .seconds(6 * 3600)

    func startProfileMaintenance() {
        removeUnusedProfiles()
        pruneIdleCaches()
        guard maintenance == nil else { return }
        maintenance = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: Self.maintenanceInterval) } catch { return }
                guard let self else { return }
                await self.removeUnusedProfiles()?.value
                await self.pruneIdleCaches()?.value
            }
        }
    }

    private func removeProfileOnceLetGo(of session: UUID) {
        guard profiles.hasOwnProfile(session) else { return }
        removeOnceLetGo(of: [BrowserTaskProfiles.folderPrefix + profiles.key(for: session)])
    }

    private func removeOnceLetGo(of folders: [String]) {
        let folders = folders.filter(BrowserTaskProfiles.isProfileFolder)
        guard !folders.isEmpty else { return }
        leaving.formUnion(folders)
        leavingChecks?.cancel()
        leavingChecks = Task { [weak self] in
            for delay in Self.leavingCheckDelays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self else { return }
                await self.removeUnusedProfiles()?.value
                self.leaving = self.leaving.filter(self.profiles.profileFolderExists)
                if self.leaving.isEmpty { return }
            }
            self?.leaving = []
        }
    }
    private(set) weak var process: CEFBrowserHostProcess?
    let paths = BrowserHostPaths.standard()
    private let notifications = LocalSystemNotificationCenter()

    private init() {
        NativeSurfaceResourceRegistry.shared.register(self)
    }

    private static var agentVisibleWindow: Duration {
#if DEBUG
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-browser-agent-visible=") }),
           let seconds = Double(argument.dropFirst("--ui-fixture-browser-agent-visible=".count)) {
            return .milliseconds(Int(seconds * 1000))
        }
#endif
        return .seconds(60)
    }

    private static var idleGrace: Duration {
#if DEBUG
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-browser-grace=") }),
           let seconds = Double(argument.dropFirst("--ui-fixture-browser-grace=".count)) {
            return .milliseconds(Int(seconds * 1000))
        }
#endif
        return .seconds(60)
    }

    private func launchProcess() throws -> CEFBrowserHostProcess {
        if NSClassFromString("XCTestCase") == nil {
            BrowserCookieCopyRepair.runOnce(root: paths.root, trash: BrowserCookieCopyRepair.trash)
            shareEarlierProfiles()
        }
        let process = try CEFBrowserHostProcess(paths: paths)
        self.process = process
        return process
    }

    private func shareEarlierProfiles() {
        let root = paths.root, trash = BrowserCookieCopyRepair.trash
        let setAside = trash.appending(path: "Yardlet task profiles \(BrowserCookieCopyRepair.backupTime(Date()))", directoryHint: .isDirectory)
        var taken: [String: String] = [:]
        guard let sorted = profiles.shareEarlierProfiles(setAside: setAside, fill: { keys in
            guard let outcome = BrowserProfileMerge.fill(root: root, from: keys, trash: trash) else { return nil }
            taken = outcome.sites
            return outcome.unread
        }), sorted.kept + sorted.moved > 0 else { return }
        signInLog.write("tasks share the default profile: \(sorted.moved) task profiles moved to it, their folders to the Trash "
                        + "(\(setAside.lastPathComponent)), \(sorted.kept) kept; the default profile took \(taken.count) sites it "
                        + "had no cookie of from them")
    }

    func surface(for token: UInt64) -> IOSurfaceRef? {
        process?.surface(for: token)
    }

    func latestFrame(of tab: BrowserTabID) -> (frame: BrowserFrame, surface: IOSurfaceRef)? {
        process?.frameRouter.latestFrame(of: tab)
    }

    func showFrames(of tab: BrowserTabID, in display: BrowserFrameDisplay) {
        guard let router = process?.frameRouter else { return }
        display.prepareForNextTab()
        router.set(display, for: tab)
        if let (frame, surface) = router.latestFrame(of: tab) { display.show(frame, surface: surface) }
    }

    func stopShowingFrames(of tab: BrowserTabID, in display: BrowserFrameDisplay) {
        process?.frameRouter.remove(display, for: tab)
    }

    func panelShows(_ tab: BrowserTabID, in view: BrowserHostView) {
        chromiumWindows.panelShows(tab, in: view)
    }

    func panelStopsShowing(_ tab: BrowserTabID, in view: BrowserHostView) {
        chromiumWindows.panelStopsShowing(tab, in: view)
    }

    func showPreviewFrames(of tab: BrowserTabID, in display: BrowserFrameDisplay) {
        guard let router = process?.frameRouter else { return }
        router.setPreview(display, for: tab)
        if let (frame, surface) = router.latestFrame(of: tab) { display.show(frame, surface: surface) }
    }

    func stopShowingPreviewFrames(of tab: BrowserTabID, in display: BrowserFrameDisplay) {
        process?.frameRouter.removePreview(display, for: tab)
    }

    func downloadFinished(_ download: BrowserDownload) {
        guard download.state == .completed else { return }
        DistributedNotificationCenter.default().post(
            name: Notification.Name("com.apple.DownloadFileFinished"), object: download.path
        )
        Task { @MainActor in
            guard await notifications.authorization().isDeliverable else { return }
            await notifications.post(
                title: L10n.string("Download finished"),
                body: download.fileName,
                identifier: "yardlet-download-\(download.id)-\(download.path.hashValue)"
            )
        }
    }

    func stop() {}

    func terminateForApplicationShutdown() {
        client.terminateHost()
        addressHistory.saveBeforeQuitting()
    }
}
