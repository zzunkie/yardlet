import AppKit
import Darwin
import Foundation
import YardletAgentTools

@MainActor
final class MacAgentToolService: NativeSurfaceResource {
    static let shared = MacAgentToolService()

    let broker: AgentToolBroker
    let tabs: BrowserAgentTabs
    let connectors: ConnectorCenter
    let vault: VaultCenter
    let computerUse = ComputerUseAgentTools()
    private let directory: URL
    private var listener: UnixSocketListener?
    private var sharesTerminal = true
    private var codeModeSetting = CodeModePreference.Mode.auto
    private var terminalSharingObserver: NSObjectProtocol?
    private(set) var externalAgents: ExternalAgentBridge?

    private struct SavedSettings: Sendable {
        let connectors: ConnectorSavedSettings
        let vault: FileVaultRepository.Snapshot?
    }

    private enum Preparation {
        case none
        case reading(Reading)
        case read(SavedSettings)
        case made
    }

    private final class Reading: @unchecked Sendable {
        private let lock = NSLock()
        private let done = DispatchGroup()
        private var settings: SavedSettings?

        init(_ read: @escaping @Sendable () -> SavedSettings) {
            done.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let settings = read()
                self.lock.withLock { self.settings = settings }
                self.done.leave()
            }
        }

        var value: SavedSettings {
            done.wait()
            return lock.withLock { settings! }
        }

        func finished() async -> SavedSettings {
            await withCheckedContinuation { continuation in
                done.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
            }
            return value
        }
    }

    private static var preparation = Preparation.none

    static func startPreparing() {
        guard case .none = preparation else { return }
        let repository = FileConnectorRepository.live()
        let builtIn = GoogleOAuth.BuiltInApp.from(info: Bundle.main.infoDictionary)
        let secrets = GoogleAccountCredentials(store: connectorCredentials().bound(to: ConnectorAccountProvider.google.credentialDestination),
                                              tokenEndpoint: GoogleOAuth.Endpoints.live.token, builtInClientID: builtIn?.clientID)
        let useFileVault = !MacVault.usesFixture
        preparation = .reading(Reading {
            var saved = repository.loadSettings()
            saved.googleMigrations = secrets.migrations(in: saved, builtIn: builtIn)
            return SavedSettings(connectors: saved, vault: useFileVault ? FileVaultRepository.live().loadSnapshot() : nil)
        })
    }

    static func prepare() async {
        startPreparing()
        guard case let .reading(reading) = preparation else { return }
        let settings = await reading.finished()
        if case .reading = preparation { preparation = .read(settings) }
    }

    nonisolated static var executableURL: URL? {
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/Helpers/\(AgentToolEnvironment.executableName)")
        if FileManager.default.isExecutableFile(atPath: bundled.path(percentEncoded: false)) { return bundled }
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent()
            .appending(path: AgentToolEnvironment.executableName)
        if let sibling, FileManager.default.isExecutableFile(atPath: sibling.path(percentEncoded: false)) { return sibling }
        return nil
    }

    private init() {
        let temporary = FileManager.default.temporaryDirectory
        Task.detached(priority: .utility) {
            Self.removeDirectoriesOfEndedRuns(in: temporary)
            AntigravityLeftoverFolder.removeIfPresent(
                cachesDirectory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        }
        let directory = temporary.appending(path: "\(Self.directoryPrefix)\(getpid())", directoryHint: .isDirectory)
        self.directory = directory
        let tabs = BrowserAgentTabs {
            MacBrowserHost.isAvailable ? MacBrowserHost.shared.client : nil
        }
        self.tabs = tabs
        let tools = BrowserAgentTools(usesMacEditingCommands: true, tabs: tabs)
        tools.setupsPictured = { image in
            await Task.detached(priority: .userInitiated) {
                VaultQRCodeReader.setups(in: VaultQRCodeReader.messages(in: image)).setups
            }.value
        }
        tools.marksPicture = { image, format, marks, width in
            await Task.detached(priority: .userInitiated) {
                BrowserScreenshotMarks.draw(image, format: format, marks: marks, cssWidth: width)
            }.value
        }
        tools.clipboardIsConcealed = { VaultClipboard.holdsConcealed() }
        tools.takesOwnProfile = { session, host, how in
            MacBrowserHost.isAvailable && MacBrowserHost.shared.takeOwnProfile(for: session, site: host, how: how)
        }
        broker = AgentToolBroker(
            environment: AgentToolBroker.Environment(
                executableURL: Self.executableURL,
                endpoint: directory.appending(path: "tools.sock").path(percentEncoded: false),
                privateDirectory: directory
            ),
            tools: tools
        )
        var connectorEnvironment = ConnectorCenter.Environment(
            repository: FileConnectorRepository.live(),
            credentials: Self.connectorCredentials(),
            http: URLSessionConnectorTransport(),
            userAgent: MacOAuthUserAgent(),
            sha256: MacOAuthUserAgent.sha256,
            clientVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        )
        connectorEnvironment.googleBuiltInApp = GoogleOAuth.BuiltInApp.from(info: Bundle.main.infoDictionary)
        connectorEnvironment.microsoftBuiltInApp = MicrosoftOAuth.BuiltInApp.from(info: Bundle.main.infoDictionary)
        connectorEnvironment.gitHubClientID = GitHubDeviceSignIn.clientID(from: Bundle.main.infoDictionary)
        connectorEnvironment.copyToClipboard = { text in
            TranscriptClipboard.copy(text)
        }
        connectorEnvironment.xcodeBridge = { XcodeBridge.locate() }
        connectorEnvironment.macData = MacEventKitStore.shared
        connectorEnvironment.es256 = MacES256Signer()
        connectorEnvironment.registries = .live
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            connectorEnvironment.programFolders = caches
                .appending(path: Bundle.main.bundleIdentifier ?? "com.zzunkie.yardlet", directoryHint: .isDirectory)
                .appending(path: "ConnectorPrograms", directoryHint: .isDirectory)
        }
        let saved: SavedSettings? = switch Self.preparation {
        case let .read(settings): settings
        case let .reading(reading): reading.value
        case .none, .made: nil
        }
        Self.preparation = .made
        connectors = ConnectorCenter(environment: connectorEnvironment, saved: saved?.connectors)
        broker.connectors = connectors
        computerUse.driver = MacComputerUseHelper()
        computerUse.scrub = { [weak broker = self.broker] in broker?.scrubPageText($0) ?? CredentialText.scrub($0) }
        computerUse.toolsChanged = { [weak broker = self.broker] in broker?.toolsMayHaveChanged() }
        broker.computerUse = computerUse
        broker.renderWidget = { code in
            let appearance = WidgetSnapshotRenderer.appAppearance()
            return await WidgetSnapshotRenderer().render(code, isDark: appearance.isDark, background: appearance.background)
        }
        connectors.onToolsChanged = { [weak broker = self.broker, weak connectors] in
            if let connectors {
                let services = connectors.agentConnectors.filter { $0.status == .connected }.map { record in
                    if let service = record.localService, service.sharesToolsAcrossAccounts { return service.name }
                    return record.name
                }
                broker?.keepConnectorReadApprovals(for: Set(services))
            }
            broker?.toolsMayHaveChanged()
        }
        vault = MacVault.makeCenter(saved: saved?.vault)
        broker.vault = vault
        vault.onToolsChanged = { [weak broker = self.broker] in broker?.toolsMayHaveChanged() }
        sharesTerminal = TerminalSharingPreference.isOn()
        CodeModePreference.convertSavedSwitch()
        codeModeSetting = CodeModePreference.mode()
        terminalSharingObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.toolPreferencesMayHaveChanged() }
        }
        broker.startEndpoint = { [unowned self] in try self.startListener() }
        NativeSurfaceResourceRegistry.shared.register(self)
    }

    private func toolPreferencesMayHaveChanged() {
        let shares = TerminalSharingPreference.isOn()
        let codeMode = CodeModePreference.mode()
        guard shares != sharesTerminal || codeMode != codeModeSetting else { return }
        sharesTerminal = shares
        codeModeSetting = codeMode
        broker.toolsMayHaveChanged()
    }

    private static func connectorCredentials() -> any ConnectorCredentialStoring {
#if DEBUG
        if ProcessInfo.processInfo.environment["YARDLET_CONNECTOR_QA_MEMORY_CREDENTIALS"] == "1" {
            return InMemoryConnectorCredentialStore()
        }
#endif
        return KeychainConnectorCredentialStore.live()
    }

    private func startListener() throws {
        let path = directory.appending(path: "tools.sock").path(percentEncoded: false)
        if listener != nil, FileManager.default.fileExists(atPath: path) { return }
        listener?.stop()
        listener = nil
        let broker = broker
        listener = try UnixSocketListener(path: path) { body, peer in
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Agent browser tool call"
            )
            defer { ProcessInfo.processInfo.endActivity(activity) }
            return await broker.respond(to: body, peer: peer)
        }
    }

#if DEBUG
    func writeQALaunchIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["YARDLET_AGENT_TOOLS_QA"], !path.isEmpty,
              let launch = broker.agentToolServer(
                  for: UUID(),
                  workspaceRoots: ProcessInfo.processInfo.environment["YARDLET_AGENT_TOOLS_QA_ROOT"].map { [URL(filePath: $0)] } ?? []
              ) else { return }
        let document: JSONValue = .object([
            "command": .string(launch.command),
            "env": .object(launch.environment.mapValues { .string($0) })
        ])
        let url = URL(filePath: path)
        guard let data = try? JSONEncoder().encode(document) else { return }
        _ = FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: data,
                                           attributes: [.posixPermissions: 0o600])
    }

    func runConnectorQAIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        if environment["YARDLET_CONNECTOR_QA_REMOVE_ALL"] == "1" {
            connectors.connectors.map(\.id).forEach(connectors.remove)
        }
        guard let request = environment["YARDLET_CONNECTOR_QA_ADD"], !request.isEmpty else { return }
        let parts = request.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let url = URL(string: parts[1]) else { return }
        if let existing = connectors.connectors.first(where: { $0.serverURL == url }) {
            if existing.status != .connected { connectors.connect(existing.id) }
        } else {
            Task {
                guard let record = try? await connectors.add(name: parts[0], serverURL: url) else { return }
                connectors.connect(record.id)
            }
        }
    }
#endif

    @discardableResult
    func makeExternalAgentBridge(host: any ExternalAgentHosting) -> ExternalAgentBridge {
        let bridge = ExternalAgentBridge(environment: ExternalAgentBridge.Environment(
            directory: ExternalAgentToolCatalog.directory(environment: ProcessInfo.processInfo.environment),
            helperPath: Self.executableURL?.path(percentEncoded: false),
            listen: { path, handler in try UnixSocketListener(path: path, cancelsOnHangUp: true, handler: handler) }))
        bridge.host = host
        bridge.vaultValues = { [weak broker] in broker?.vaultValues ?? VaultScrubList() }
        externalAgents = bridge
        bridge.start()
        return bridge
    }

    func stop() {}

    func terminateForApplicationShutdown() {
        externalAgents?.shutDown()
        computerUse.turnOff()
        connectors.finishSaving()
        listener?.stop()
        listener = nil
        try? FileManager.default.removeItem(at: directory)
    }

    nonisolated static func process(_ process: Int32, descendsFromAnyOf ancestors: Set<Int32>) -> Bool {
        var current = process
        for _ in 0..<64 {
            if ancestors.contains(current) { return true }
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
            guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
            let parent = info.kp_eproc.e_ppid
            guard parent > 1, parent != current else { return false }
            current = parent
        }
        return false
    }

    private nonisolated static let directoryPrefix = "Yardlet-tools-"

    private nonisolated static func removeDirectoriesOfEndedRuns(in temporary: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix(directoryPrefix) {
            guard let pid = Int32(name.dropFirst(directoryPrefix.count)), pid != getpid() else { continue }
            if kill(pid, 0) != 0, errno == ESRCH {
                try? FileManager.default.removeItem(at: temporary.appending(path: name))
            }
        }
    }
}
