import Foundation
import WinSDK
import YardletAgentTools

@MainActor
final class WindowsAgentToolService {
    static let shared = WindowsAgentToolService()

    let broker: AgentToolBroker
    private let tabs: BrowserAgentTabs
    private let browserTools: BrowserAgentTools
    let connectors: ConnectorCenter
    let vault: VaultCenter?
    private(set) var externalAgents: ExternalAgentBridge?
    var confirmsSignIn: (@MainActor (ConnectorSignInConfirmation) async -> Bool)?
    var bringsForward: @MainActor () -> Void = {}
    private let directory: URL
    private let endpoint: String
    private var listener: WindowsNamedPipeListener?
    private var sharesTerminal = TerminalSharingPreference.isOn()
    private var preferenceChanges: (any NSObjectProtocol)?

    nonisolated static var executableURL: URL? {
        guard let app = Bundle.main.executableURL else { return nil }
        let helper = app.deletingLastPathComponent().appending(path: "\(AgentToolEnvironment.executableName).exe")
        return ExecutableLookup.current.isProgram(helper) ? helper : nil
    }

    private init() {
        let temporary = FileManager.default.temporaryDirectory
        Task.detached(priority: .utility) { Self.removeDirectoriesOfEndedRuns(in: temporary) }
        directory = temporary.appending(path: "\(Self.directoryPrefix)\(GetCurrentProcessId())", directoryHint: .isDirectory)
        endpoint = WindowsNamedPipe.endpoint(prefix: Self.directoryPrefix)
        tabs = BrowserAgentTabs { AppBrowser.shared.client }
        var environment = AgentToolBroker.Environment(executableURL: Self.executableURL, endpoint: endpoint,
                                                      privateDirectory: directory)
        environment.isEnabled = { AgentToolPreference.isEnabled() }
        let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: tabs)
        tools.marksPicture = WindowsScreenshotMarks.marked
        tools.clipboardIsConcealed = { WindowsClipboard.holdsConcealed }
        tools.setupsPictured = { OneTimeCodeSetup.setups(in: await VaultQRCodeReader.messages(in: $0)).setups }
        browserTools = tools
        broker = AgentToolBroker(environment: environment, tools: tools)
        broker.codeModeSetting = { .off }
        broker.showsWidgets = AppBrowser.isAvailable
        broker.renderWidget = { await WidgetSnapshot.render($0) }
        let connectorEnvironment = Self.connectorEnvironment()
        connectors = ConnectorCenter(environment: connectorEnvironment)
        let programFolders = connectorEnvironment.programFolders
        Task.detached(priority: .utility) { await ConnectorPrograms.removeLeftFolders(in: programFolders) }
        broker.connectors = connectors
        connectors.onToolsChanged = { [weak broker, weak connectors] in
            if let connectors {
                let services = connectors.agentConnectors.filter { $0.status == .connected }.map { record in
                    if let service = record.localService, service.sharesToolsAcrossAccounts { return service.name }
                    return record.name
                }
                broker?.keepConnectorReadApprovals(for: Set(services))
            }
            broker?.toolsMayHaveChanged()
        }
        vault = AppBrowser.isAvailable ? WindowsVault.makeCenter() : nil
        broker.vault = vault
        vault?.onToolsChanged = { [weak broker] in broker?.toolsMayHaveChanged() }
        if environment.executableURL == nil { QAEventLog.shared.write("agent tools: the helper program is missing") }
        broker.startEndpoint = { [unowned self] in
            do {
                try startListener()
            } catch {
                QAEventLog.shared.write("agent tools: not offered: \(QAEventLog.masked(error))")
                throw error
            }
        }
        preferenceChanges = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.terminalSharingMayHaveChanged() }
        }
    }

    private func terminalSharingMayHaveChanged() {
        let shares = TerminalSharingPreference.isOn()
        guard shares != sharesTerminal else { return }
        sharesTerminal = shares
        broker.toolsMayHaveChanged()
    }

    func takeUnneededUploads() -> [URL] { browserTools.givenFiles.takeUnneeded() }

    func browserStarted() {
        guard !broker.showsWidgets else { return }
        broker.showsWidgets = true
        broker.toolsMayHaveChanged()
    }

    func attach(to model: AppModel) {
        model.agentTools = broker
        tabs.prepareSession = { [weak model] in _ = model?.taskWorkspaces.state(for: $0) }
        broker.handoffs = model
        model.followBrowserWaits(of: AppBrowser.shared.client)
        model.scheduledTasks.browserProfiles = AppBrowser.shared.profiles
        AppBrowser.shared.profiles.parentOf = { [weak model] id in
            model?.store.sessions.first { $0.id == id }?.startedFromTaskID ?? model?.sessionTools.runs[id]?.hostTaskID
        }
        broker.suggestions = model
        broker.sessions = model
        broker.schedules = model
        broker.approvals = model
        broker.isTaskInTurn = { [weak model] in model?.isInTurn($0) ?? false }
        broker.callerProcessCheck = { [weak model] session, process in
            guard let roots = model?.agentToolHarnessProcesses(for: session) else { return true }
            guard let process else { return false }
            return WindowsProcessAncestry.process(process, descendsFromAnyOf: roots)
        }
        model.sessionTools.runDirectory = Self.runDirectory()
        model.sessionTools.letsGoOfFinishedRuns = true
        if model.yardletInstructions == nil { model.yardletInstructions = Self.instructions() }
        model.connectorCenter = connectors
        model.settingsVault = vault
        vault?.describeTask = { [weak model] in model?.vaultTaskDescription($0) }
        vault?.notify = { [weak model] title, body, sessionID in
            Task { await model?.postVaultNotification(title: title, body: body, sessionID: sessionID) }
        }
        connectors.googleWorkspaceResponder = { [weak model] in model?.googleWorkspaceResponder(for: $0) }
        connectors.setNativeHomes { [weak model] in
            NativeMCPHome.all(connections: model?.connections.connections ?? [])
        }
        bringsForward = { [weak model] in model?.bringForwardFromMenuBar() }
        if !QABackground.isOn || ProcessInfo.processInfo.environment[ExternalAgentToolCatalog.directoryVariable] != nil {
            makeExternalAgentBridge(host: model)
        }
#if DEBUG
        connectors.followQARequest()
#endif
    }

    private func makeExternalAgentBridge(host: any ExternalAgentHosting) {
        guard externalAgents == nil else { return }
        let bridge = ExternalAgentBridge(environment: ExternalAgentBridge.Environment(
            directory: ExternalAgentToolCatalog.directory(environment: ProcessInfo.processInfo.environment),
            helperPath: Self.executableURL?.nativePath,
            listen: { try WindowsExternalAgentListener(nameFile: $0, handler: $1) }))
        bridge.host = host
        bridge.vaultValues = { [weak broker] in broker?.vaultValues ?? VaultScrubList() }
        externalAgents = bridge
        bridge.start()
    }

    private static func connectorEnvironment() -> ConnectorCenter.Environment {
        let signIns = WindowsBuiltInSignIns.read()
        var environment = ConnectorCenter.Environment(
            repository: connectorList(),
            credentials: connectorCredentials(),
            http: WindowsHTTPTransport.live() ?? URLSessionConnectorTransport(),
            userAgent: WindowsOAuthUserAgent(
                confirmation: { await WindowsAgentToolService.shared.confirmsSignIn?($0) ?? false },
                bringForward: { WindowsAgentToolService.shared.bringsForward() }),
            sha256: WindowsOAuthUserAgent.sha256,
            clientVersion: PrivateFeedbackContext.installedVersion ?? "0"
        )
        if let transport = WindowsHTTPTransport.live(followsRedirects: false) { environment.googleWorkspaceTransport = transport }
        environment.googleBuiltInApp = GoogleOAuth.BuiltInApp.from(info: signIns)
        environment.microsoftBuiltInApp = MicrosoftOAuth.BuiltInApp.from(info: signIns)
        environment.gitHubClientID = GitHubDeviceSignIn.clientID(from: signIns)
        environment.es256 = AppStoreConnectSigner()
        environment.copyToClipboard = { ConversationStyle.copy($0, tells: false) }
        environment.registries = .live
        if let root = try? AppModel.windowsStorageRootURL() {
            environment.programFolders = root.appending(path: "ConnectorPrograms", directoryHint: .isDirectory)
        }
        return environment
    }

    private static func runDirectory() -> URL {
#if DEBUG
        if let folder = ProcessInfo.processInfo.environment["YARDLET_AGENT_RUNS_QA_FOLDER"], !folder.isEmpty {
            return URL(filePath: folder, directoryHint: .isDirectory)
        }
#endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
            .appending(path: "agent-runs", directoryHint: .isDirectory)
    }

    private static func instructions() -> YardletInstructionsStore {
#if DEBUG
        if let folder = ProcessInfo.processInfo.environment["YARDLET_INSTRUCTIONS_QA_FOLDER"], !folder.isEmpty {
            return YardletInstructionsStore(directory: URL(filePath: folder))
        }
#endif
        return YardletInstructionsStore.live()
    }

    private static func connectorList() -> any ConnectorRepository {
#if DEBUG
        if let file = ProcessInfo.processInfo.environment["YARDLET_CONNECTOR_QA_LIST"], !file.isEmpty {
            return FileConnectorRepository(fileURL: URL(filePath: file))
        }
#endif
        return FileConnectorRepository.live()
    }

    private static func connectorCredentials() -> any ConnectorCredentialStoring {
#if DEBUG
        if ProcessInfo.processInfo.environment["YARDLET_CONNECTOR_QA_MEMORY_CREDENTIALS"] == "1" {
            return InMemoryConnectorCredentialStore()
        }
#endif
        return WindowsConnectorCredentialStore.live()
    }

    func shutDown() {
        WindowsPasswordClipboard.clearBeforeQuit()
        externalAgents?.shutDown()
        connectors.finishSaving()
        listener?.stop()
        listener = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func startListener() throws {
        if listener != nil { return }
        try WindowsPrivateFolder.prepare(directory.nativePath)
        let broker = broker
        listener = try WindowsNamedPipeListener(path: endpoint) { body, peer in
            await broker.respond(to: body, peer: peer)
        }
    }

    private nonisolated static let directoryPrefix = "Yardlet-tools-"

    private nonisolated static func removeDirectoriesOfEndedRuns(in temporary: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.nativePath)) ?? []
        for name in names where name.hasPrefix(directoryPrefix) {
            guard let process = Int32(name.dropFirst(directoryPrefix.count)), DWORD(bitPattern: process) != GetCurrentProcessId(),
                  WindowsProcessStatus.hasExited(process) else { continue }
            try? FileManager.default.removeItem(at: temporary.appending(path: name, directoryHint: .isDirectory))
        }
    }
}

enum WindowsProcessAncestry {
    static func process(_ process: Int32, descendsFromAnyOf ancestors: Set<Int32>) -> Bool {
        let table = snapshot()
        var current = DWORD(bitPattern: process)
        var childCreated = creationTime(of: current)
        for _ in 0..<64 {
            if ancestors.contains(Int32(bitPattern: current)) { return true }
            guard let parent = table[current], parent != 0, parent != current else { return false }
            let parentCreated = creationTime(of: parent)
            if let parentCreated, let childCreated, parentCreated > childCreated { return false }
            current = parent
            childCreated = parentCreated
        }
        return false
    }

    static func members(_ processes: [Int32]) -> [Int32: WindowsConsoleTree.Member] {
        let table = snapshot()
        return processes.reduce(into: [:]) { members, process in
            let id = DWORD(bitPattern: process)
            guard let created = creationTime(of: id) else { return }
            let parent = table[id].flatMap { parent in
                creationTime(of: parent).map { $0 <= created } == true ? Int32(bitPattern: parent) : nil
            }
            members[process] = .init(parent: parent, hasOwnWindows: hasOwnWindows(id))
        }
    }

    static func hasConsoleChild(_ process: Int32) -> Bool {
        let parent = DWORD(bitPattern: process)
        guard let parentCreated = creationTime(of: parent) else { return false }
        return snapshot().contains { child, of in
            of == parent && creationTime(of: child).map { $0 >= parentCreated } == true && !hasOwnWindows(child)
        }
    }

    static func newestConsoleChild(_ process: Int32) -> (process: Int32, program: String)? {
        let parent = DWORD(bitPattern: process)
        guard let parentCreated = creationTime(of: parent) else { return nil }
        let children = snapshot().compactMap { child, of -> (process: DWORD, created: UInt64)? in
            guard of == parent, let created = creationTime(of: child), created >= parentCreated, !hasOwnWindows(child) else { return nil }
            return (child, created)
        }
        guard let newest = children.max(by: { $0.created < $1.created }), let program = program(of: newest.process) else { return nil }
        return (Int32(bitPattern: newest.process), program)
    }

    private static func hasOwnWindows(_ process: DWORD) -> Bool {
        guard let program = program(of: process) else { return false }
        let kind = program.withCString(encodedAs: UTF16.self) { SHGetFileInfoW($0, 0, nil, 0, UINT(SHGFI_EXETYPE)) }
        return kind != 0 && kind >> 16 != 0
    }

    private static func program(of process: DWORD) -> String? {
        guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, process) else { return nil }
        defer { CloseHandle(handle) }
        var path = [WCHAR](repeating: 0, count: 32_768)
        var length = DWORD(path.count)
        guard QueryFullProcessImageNameW(handle, 0, &path, &length) else { return nil }
        return String(decoding: path.prefix(Int(length)), as: UTF16.self)
    }

    private static func snapshot() -> [DWORD: DWORD] {
        guard let handle = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), handle != INVALID_HANDLE_VALUE else {
            return [:]
        }
        defer { CloseHandle(handle) }
        var table: [DWORD: DWORD] = [:]
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        guard Process32FirstW(handle, &entry) else { return [:] }
        repeat {
            table[entry.th32ProcessID] = entry.th32ParentProcessID
        } while Process32NextW(handle, &entry)
        return table
    }

    private static func creationTime(of process: DWORD) -> UInt64? {
        guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, process) else { return nil }
        defer { CloseHandle(handle) }
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(handle, &created, &exited, &kernel, &user) else { return nil }
        return UInt64(created.dwHighDateTime) << 32 | UInt64(created.dwLowDateTime)
    }
}
