import Foundation
import Observation
import YardletRemote

enum ModelAccessKind: String, Codable, Sendable {
    case includedService, externalProvider, configuredProvider

    var title: String {
        switch self {
        case .includedService: L10n.string("Included model service")
        case .externalProvider: L10n.string("External model provider")
        case .configuredProvider: L10n.string("Configured model provider")
        }
    }
}

struct HarnessConnectionCapabilities: Sendable {
    let access: ModelAccessKind
    let supportsSeparateHome: Bool
    let allowsAutomaticAssignment: Bool

    static func capabilities(for harness: HarnessKind) -> Self {
        let external: Set<HarnessKind> = [.pi, .openCode, .hermes]
        let separate: Set<HarnessKind> = [.codex, .claudeCode, .pi, .openCode, .hermes, .kimiCode, .grokBuild]
        return Self(
            access: external.contains(harness) ? .externalProvider
                : [.codex, .claudeCode].contains(harness) ? .configuredProvider : .includedService,
            supportsSeparateHome: separate.contains(harness),
            allowsAutomaticAssignment: harness != .antigravityCLI
        )
    }
}

struct ProviderConnection: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    let harness: HarnessKind
    let providerID: String?
    let homePath: String?
    let credentialSelector: String?

    var consoleTitle: String {
        name == harness.displayName ? name : "\(name) · \(harness.displayName)"
    }

    var providerDisplayName: String { Self.providerDisplayName(providerID) }

    private static let numberedNameFormats = L10n.translations(of: "%@ account %lld")

    var hasAutomaticName: Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != harness.displayName else { return true }
        return Self.numberedNameFormats.contains { format in
            let parts = format.replacingOccurrences(of: "%@", with: harness.displayName).components(separatedBy: "%lld")
            guard parts.count == 2, name.count > parts[0].count + parts[1].count,
                  name.hasPrefix(parts[0]), name.hasSuffix(parts[1]) else { return false }
            return name.dropFirst(parts[0].count).dropLast(parts[1].count).allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    static func providerDisplayName(_ providerID: String?) -> String {
        switch providerID {
        case "openai-codex", "openai_codex": "ChatGPT (OpenAI)"
        case "openai": "OpenAI API"
        case "anthropic": "Anthropic"
        case "github-copilot": "GitHub Copilot"
        case "google": "Google Gemini"
        case "openrouter": "OpenRouter"
        case let value?: value
        case nil: L10n.string("Provider configured by harness")
        }
    }

    var environment: [String: String] {
        let rules = PathRules.current
        guard let homePath = homePath.map({ rules.isWindows ? rules.nativePath($0) : $0 }) else { return [:] }
        var values: [String: String]
        switch harness {
        case .codex: values = ["CODEX_HOME": homePath, "YARDLET_NATIVE_CODEX_HOME": homePath]
        case .claudeCode: values = ["CLAUDE_CONFIG_DIR": homePath]
        case .pi: values = ["PI_CODING_AGENT_DIR": homePath]
        case .hermes: values = ["HERMES_HOME": homePath]
        case .kimiCode: values = ["KIMI_CODE_HOME": homePath]
        case .grokBuild: values = ["GROK_HOME": homePath]
        case .openCode:
            values = ["XDG_DATA_HOME": homePath + "/data", "XDG_CONFIG_HOME": homePath + "/config",
                    "XDG_STATE_HOME": homePath + "/state", "XDG_CACHE_HOME": homePath + "/cache"]
        default: values = [:]
        }
        values["YARDLET_ACCOUNT_ENVIRONMENT"] = "isolated"
        return values
    }

    var launchArguments: [String] {
        if let providerID, harness == .pi {
            return ["--provider", providerID]
        }
        return []
    }

    func validate(for expectedHarness: HarnessKind) throws {
        guard harness == expectedHarness, !id.isEmpty, !name.isEmpty else {
            throw ProviderConnectionError.invalidBinding
        }
        if let homePath {
            guard HarnessConnectionCapabilities.capabilities(for: harness).supportsSeparateHome,
                  PathRules.current.isAbsolute(homePath), !homePath.contains("\0") else {
                throw ProviderConnectionError.invalidBinding
            }
        }
        guard credentialSelector == nil else { throw ProviderConnectionError.invalidBinding }
        if let providerID {
            guard providerID.range(of: #"^[a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil else {
                throw ProviderConnectionError.invalidBinding
            }
        }
    }

    func codexEnvironmentManager() -> CodexEnvironmentManager? {
        guard harness == .codex, let homePath else { return nil }
        return CodexEnvironmentManager(paths: CodexEnvironmentPaths(
            nativeHomeURL: URL(filePath: homePath), yardletRootURL: CodexEnvironmentPaths.live().yardletRootURL
        ), isolatesAccountEnvironment: true)
    }
}

enum ClaudeConversationStorage {
    static func projectsDirectory(
        for connection: ProviderConnection?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let url = ClaudeSubagentTranscriptReader.configDirectory(connection: connection, environment: environment)
            .appending(path: "projects", directoryHint: .isDirectory).resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return url.standardizedFileURL.path(percentEncoded: false)
    }

    static func isShared(
        _ first: ProviderConnection?, _ second: ProviderConnection?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let lhs = projectsDirectory(for: first, environment: environment),
              let rhs = projectsDirectory(for: second, environment: environment) else { return false }
        return lhs == rhs
    }
}

enum TaskAccountSwitch {
    static func supports(_ harness: HarnessKind) -> Bool { harness == .claudeCode || harness == .codex }

    static func copiesConversations(_ harness: HarnessKind) -> Bool { harness == .codex }

    static let defaultCodex = ProviderConnection(id: AccountChoice.nativeID(for: .codex), name: HarnessKind.codex.displayName,
        harness: .codex, providerID: nil, homePath: nil, credentialSelector: nil)

    static let defaultClaudeCode = ProviderConnection(id: AccountChoice.nativeID(for: .claudeCode),
        name: HarnessKind.claudeCode.displayName, harness: .claudeCode, providerID: nil, homePath: nil,
        credentialSelector: nil)

    static func defaultAccount(for harness: HarnessKind) -> ProviderConnection? {
        switch harness {
        case .codex: defaultCodex
        case .claudeCode: defaultClaudeCode
        default: nil
        }
    }

    static func isDefault(_ connection: ProviderConnection) -> Bool {
        defaultAccount(for: connection.harness) == connection
    }

    static func binding(for target: ProviderConnection) -> ProviderConnection? {
        isDefault(target) ? nil : target
    }

    static func target(for binding: ProviderConnection?, harness: HarnessKind) -> ProviderConnection? {
        binding ?? defaultAccount(for: harness)
    }

    static func homes(for session: SessionRecord, target: ProviderConnection, defaultHome: URL) -> (URL, URL)? {
        guard session.harness == .codex, session.environmentScope == .native,
              let id = session.providerSessionID, UUID(uuidString: id) != nil,
              session.connection?.id != target.id, target != defaultCodex || session.connection != nil else { return nil }
        func home(_ connection: ProviderConnection?) -> URL? {
            guard let connection else { return defaultHome }
            guard connection.id != defaultCodex.id, (try? connection.validate(for: .codex)) != nil,
                  let path = connection.homePath else { return nil }
            return URL(filePath: path)
        }
        guard let source = home(session.connection)?.resolvingSymlinksInPath(),
              let destination = home(binding(for: target))?.resolvingSymlinksInPath(),
              !Project.isSamePath(source, destination) else { return nil }
        return (source, destination)
    }

    static func allows(_ connection: ProviderConnection, for session: SessionRecord, defaultHome: URL? = nil,
                       environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard connection.harness == session.harness else { return false }
        switch session.harness {
        case .codex:
            return homes(for: session, target: connection, defaultHome: defaultHome ?? CodexEnvironmentPaths.live().nativeHomeURL) != nil
        case .claudeCode:
            if connection == defaultClaudeCode {
                return session.connection != nil
                    && ClaudeConversationStorage.isShared(session.connection, nil, environment: environment)
            }
            return session.connection?.id != connection.id && connection.homePath != nil
                && connection.credentialSelector == nil
                && ClaudeConversationStorage.isShared(session.connection, connection, environment: environment)
        default:
            return false
        }
    }
}

extension TaskAccountSwitch {
    static func sharesConversations(_ first: ProviderConnection?, _ second: ProviderConnection?, harness: HarnessKind,
                                    environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if first?.id == second?.id { return true }
        return harness == .claudeCode && ClaudeConversationStorage.isShared(first, second, environment: environment)
    }
}

struct AccountTaskMove: Equatable {
    let target: ProviderConnection
    var waiting = 0
    var failure: String?
    var isConfirmed = false
    var expectedAccount: String? = nil

    var isUnderway: Bool { isConfirmed && failure == nil }
}

struct AccountTaskCount: Equatable {
    var listed = 0
    var archived = 0
    var working = 0
    var total: Int { listed + archived }
}

enum ProviderConnectionError: LocalizedError {
    case invalidBinding, unreadableStore, signedOut, paymentRequired
    case signOutFailed(String)
    var errorDescription: String? {
        switch self {
        case .signOutFailed(let harness): L10n.format("%@ could not sign out, so nothing was deleted.", harness)
        case .invalidBinding: L10n.string("This account connection is not valid for the selected harness.")
        case .unreadableStore: L10n.string("Saved connections could not be read. Existing data has been preserved.")
        case .paymentRequired: AccountAuthState.paymentRequired.displayName
        case .signedOut: L10n.string("This account is not signed in. Sign in from Accounts, then choose it again.")
        }
    }
}

typealias AccountSnapshotLoader = @Sendable (HarnessDescriptor, URL?) async -> HarnessAccountSnapshot
typealias ConnectionSnapshotLoader = @Sendable (ProviderConnection, URL?) async -> HarnessAccountSnapshot
typealias UsageResetRunner = @MainActor (AccountChoice, String, String?) async throws -> AccountUsageResetOutcome

enum UsageResetState: Equatable {
    case using
    case answered(AccountUsageResetOutcome, left: Int?)
    case failed(String)
}

enum AccountCheckPolicy: Equatable, Sendable {
    case ifStale
    case ifOlderThan(TimeInterval)
    case refresh
    case restart
}

struct AccountReadToken: Equatable, Sendable {
    let key: String
    let generation: Int
}

@MainActor @Observable
final class ProviderConnectionStore {
    private(set) var connections: [ProviderConnection] = [] {
        didSet { if connections != oldValue { onAccountsChange?() } }
    }
    private(set) var snapshots: [String: HarnessAccountSnapshot] = [:] {
        didSet { onReadingsChange?() }
    }
    private(set) var defaultSnapshots: [HarnessKind: HarnessAccountSnapshot] = [:] {
        didSet { onReadingsChange?() }
    }
    private(set) var errorMessage: String?
    private(set) var readingStatus: [String: AccountReadingStatus] = [:]
    private(set) var checkingKeys: Set<String> = []
    private(set) var duplicateOwners: [String: String] = [:]
    private(set) var heldAccountReads: Set<String> = []
    @ObservationIgnored private var recentRegistrations: [HarnessKind: (accounts: [ProviderConnection], runtime: URL?, at: Date)] = [:]
    @ObservationIgnored private var registrationChecks: [HarnessKind: RegistrationCheck] = [:]
    @ObservationIgnored var registrationLoader: AccountRegistration.Loader?

    private struct RegistrationCheck {
        let id: UUID
        let accounts: [ProviderConnection]
        let executable: URL?
        let task: Task<[String: AccountRegistration], Never>
    }

    private var remoteKnownAccounts: [String: RememberedAccount] = [:]
    var knownAccounts: [String: RememberedAccount] {
        if isRemoteStore { return remoteKnownAccounts }
        return cache.entries.compactMapValues(\.knownAccount)
    }
    private(set) var automaticAssignment: [String: Bool] = [:]
    private(set) var picksNewTaskAccount = true
    private(set) var chosenNewTaskAccounts: Set<HarnessKind> = []
    private var selectedIDs: [HarnessKind: String] = [:]
    var selection: [HarnessKind: String] {
        get { selectedIDs }
        set {
            var resolved = newValue
            for (harness, id) in newValue {
                if let owner = duplicateOwners[id], owner != id, duplicateOwners[owner] == nil {
                    resolved[harness] = owner == AccountChoice.nativeID(for: harness) ? nil : owner
                }
            }
            guard selectedIDs != resolved else { return }
            selectedIDs = resolved
            onSelectionChange?(resolved)
        }
    }
    @ObservationIgnored var onAccountsChange: (() -> Void)?
    @ObservationIgnored var onSelectionChange: (([HarnessKind: String]) -> Void)?
    @ObservationIgnored var onRemove: ((ProviderConnection) -> Void)?
    @ObservationIgnored var onReadingsChange: (() -> Void)?
    @ObservationIgnored var isRemoteStore = false
    @ObservationIgnored var onRemoteChoose: ((AccountChoice) -> Void)?
    @ObservationIgnored var onRemoteChooseAutomatic: ((HarnessKind) -> Void)?
    @ObservationIgnored var onRemoteSetPicksNewTaskAccount: ((Bool) -> Void)?
    @ObservationIgnored var onRemoteSetAutomaticAssignment: ((AccountChoice, Bool) -> Void)?
    @ObservationIgnored var onRemoteCheck: ((Set<HarnessKind>, AccountCheckPolicy) async -> Void)?
    @ObservationIgnored var codexEnvironmentManager: CodexEnvironmentManager?
    @ObservationIgnored var defaultLoader: AccountSnapshotLoader?
    @ObservationIgnored var connectionLoader: ConnectionSnapshotLoader?
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored var defaultLoginEnvironment = ProcessInfo.processInfo.environment
    @ObservationIgnored var onSignedIn: ((_ harness: HarnessKind, _ connection: ProviderConnection?,
                                          _ isFirstReading: Bool) -> Void)?
    @ObservationIgnored var onSubscriptionPaid: ((_ harness: HarnessKind, _ connection: ProviderConnection?) -> Void)?
    @ObservationIgnored var accountsRoot = CodexEnvironmentPaths.live().yardletRootURL.appending(path: "connections")
    @ObservationIgnored var homeURL = FileManager.default.homeDirectoryForCurrentUser
    @ObservationIgnored var moveToTrash: @MainActor (URL) async throws -> Void = { url in
        try await Task.detached(priority: .userInitiated) { try Trash.move(url) }.value
    }
    private(set) var discoveredHomes: [DiscoveredAccountHome] = []
    private(set) var taskMoves: [String: AccountTaskMove] = [:]
    private(set) var deletions = AccountDeletions()
    @ObservationIgnored private var readFailed = false
    @ObservationIgnored private var cache: AccountSnapshotCache
    @ObservationIgnored private var runningChecks: [String: RunningCheck] = [:]
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var confirmedAt: [String: Date] = [:]
    @ObservationIgnored private var liveUpdateClients = 0
    @ObservationIgnored private var liveBroker: HarnessAccountBroker?
    @ObservationIgnored private var liveUpdates: Task<Void, Never>?
    private(set) var usageResetStates: [String: UsageResetState] = [:]
    @ObservationIgnored private var unansweredResetAttempts: [String: String] = [:]
    @ObservationIgnored var usageResetRunner: UsageResetRunner?
    #if DEBUG
    var usesFixtureSnapshots = false
    #endif

    static let freshnessInterval: TimeInterval = 60

    private struct RunningCheck {
        let generation: Int
        let task: Task<Void, Never>
    }

    init(fileURL: URL? = nil, snapshotCacheURL: URL? = nil, defaults: UserDefaults? = nil,
         defaultLoader: AccountSnapshotLoader? = nil, connectionLoader: ConnectionSnapshotLoader? = nil) {
        self.fileURL = fileURL
        self.defaults = defaults
        automaticAssignment = defaults?.dictionary(forKey: Self.automaticAssignmentKey) as? [String: Bool] ?? [:]
        picksNewTaskAccount = defaults?.object(forKey: Self.picksNewTaskAccountKey) as? Bool ?? true
        chosenNewTaskAccounts = Set((defaults?.stringArray(forKey: Self.chosenNewTaskAccountsKey) ?? [])
            .map(HarnessKind.init(rawValue:)))
        self.defaultLoader = defaultLoader
        self.connectionLoader = connectionLoader
        cache = AccountSnapshotCache(fileURL: snapshotCacheURL)
        if let fileURL {
            do {
                let saved = try StateFile.data(fileURL)
                    .map { try JSONDecoder().decode([ProviderConnection].self, from: $0) } ?? []
                connections = saved.filter { !HarnessCatalog.retired.contains($0.harness) }
                guard Set(connections.map(\.id)).count == connections.count else { throw ProviderConnectionError.invalidBinding }
                for connection in connections { try connection.validate(for: connection.harness) }
                if connections.count != saved.count { try? Self.write(connections, to: fileURL) }
            } catch {
                readFailed = true
                connections = []
                errorMessage = ProviderConnectionError.unreadableStore.localizedDescription
            }
        }
        forgetBarredAssignmentAnswers()
        restoreRememberedReadings()
        restoreTaskMoves()
    }

    static func live() -> ProviderConnectionStore {
        let root = CodexEnvironmentPaths.live().yardletRootURL
        return Self(fileURL: root.appending(path: "provider-connections.json"),
            snapshotCacheURL: root.appending(path: snapshotCacheFileName), defaults: .yardlet)
    }

    static let automaticAssignmentKey = "Yardlet.automaticAccountAssignment"
    static let picksNewTaskAccountKey = "Yardlet.automaticNewTaskAccount"
    static let chosenNewTaskAccountsKey = "Yardlet.chosenNewTaskAccounts"
    static let taskMovesKey = "Yardlet.accountTaskMoves"

    static let snapshotCacheFileName = "account-snapshots.json"

    private func restoreRememberedReadings() {
        guard !readFailed else { return }
        for connection in connections {
            guard let entry = cache.entries[connection.id], entry.harness == connection.harness,
                  entry.state != .actionRequired else { continue }
            snapshots[connection.id] = entry.snapshot(id: connection.id)
            readingStatus[connection.id] = .remembered
        }
        for harness in HarnessCatalog.builtIns.map(\.id) {
            let key = AccountSnapshotCache.defaultKey(for: harness)
            guard let entry = cache.entries[key], entry.harness == harness, entry.state != .actionRequired else { continue }
            defaultSnapshots[harness] = entry.snapshot(
                id: harness == .pi ? "pi:\(entry.providerID ?? "openai-codex")" : harness.rawValue)
            readingStatus[key] = .remembered
        }
        cache.retain(keys: Set(connections.map(\.id)))
    }

    private func accept(_ snapshot: HarnessAccountSnapshot, key: String,
                        current: HarnessAccountSnapshot?, rechecksSubscription: Bool = false) -> HarnessAccountSnapshot {
        var snapshot = snapshot
        if snapshot.state == .signedIn, !rechecksSubscription, let entry = cache.entries[key],
           entry.state == .paymentRequired {
            let reported = RememberedAccount(label: snapshot.accountLabel, organization: snapshot.accountOrganization)
            func differs(_ old: String?, _ new: String?) -> Bool {
                guard let old, let new else { return false }
                return old.caseInsensitiveCompare(new) != .orderedSame
            }
            if !differs(entry.accountLabel, reported?.label), !differs(entry.accountOrganization, reported?.organization) {
                snapshot.accountLabel = reported?.label ?? entry.accountLabel
                snapshot.accountOrganization = reported?.organization ?? entry.accountOrganization
                snapshot.state = .paymentRequired
                snapshot.detail = snapshot.state.displayName
            }
        }
        let shown: HarnessAccountSnapshot
        switch snapshot.state {
        case .signedIn, .signedOut, .paymentRequired:
            let usageFailed = snapshot.state != .signedOut && snapshot.usageProbeFailed == true
            if usageFailed,
               let current, current.state == .signedIn, current.accountLabel == snapshot.accountLabel,
               current.accountOrganization == snapshot.accountOrganization,
               current.usage.contains(where: { $0.evidence == .exactQuota }) {
                shown = snapshot.replacingUsage(current.usage, checkedAt: current.checkedAt)
            } else {
                shown = snapshot
            }
            readingStatus[key] = usageFailed ? .checkFailed : .current
            cache.remember(shown, key: key)
        case .unknown:
            if let current, current.state == .signedIn || current.state == .paymentRequired {
                readingStatus[key] = .checkFailed
                shown = current
            } else {
                readingStatus[key] = .current
                shown = snapshot
            }
        case .actionRequired:
            if cache.entries[key]?.state != .paymentRequired { cache.remember(snapshot, key: key) }
            readingStatus[key] = .current
            shown = snapshot
        case .unavailable:
            readingStatus[key] = .current
            shown = snapshot
        }
        confirmedAt[key] = readingStatus[key] == .current && snapshot.state != .unavailable ? Date() : nil
        return shown
    }

    func isChecking(_ choice: AccountChoice) -> Bool { checkingKeys.contains(choice.id) }

    func isCheckingDefault(_ harness: HarnessKind) -> Bool {
        checkingKeys.contains(AccountSnapshotCache.defaultKey(for: harness))
    }

    func isChecking(anyOf harnesses: some Sequence<HarnessKind>) -> Bool {
        let wanted = Set(harnesses)
        guard !wanted.isEmpty, !checkingKeys.isEmpty else { return false }
        let keys = Set(wanted.map(AccountSnapshotCache.defaultKey(for:)))
            .union(connections.filter { wanted.contains($0.harness) }.map(\.id))
        return !checkingKeys.isDisjoint(with: keys)
    }

    func isFresh(_ key: String, now: Date = Date(), within: TimeInterval = freshnessInterval) -> Bool {
        guard (readingStatus[key] ?? .current) == .current, let confirmed = confirmedAt[key] else { return false }
        return now.timeIntervalSince(confirmed) < within
    }

    func readingStatus(for choice: AccountChoice) -> AccountReadingStatus? { readingStatus[choice.id] }

    func connections(for harness: HarnessKind) -> [ProviderConnection] {
        connections.filter { $0.harness == harness }
    }

    func displayName(of connection: ProviderConnection) -> String {
        if TaskAccountSwitch.isDefault(connection) { return choice(for: connection.harness, connection: nil).fullTitle }
        func name(_ choice: AccountChoice) -> String {
            guard let connection = choice.connection, !connection.hasAutomaticName,
                  connection.name.caseInsensitiveCompare(choice.title) != .orderedSame else { return choice.fullTitle }
            return connection.name
        }
        let choices = choices(for: [connection.harness], includingMoving: true).filter { $0.connection != nil }
        guard let choice = choices.first(where: { $0.connection?.id == connection.id }) else {
            return connection.hasAutomaticName ? connection.harness.displayName : connection.name
        }
        let shown = name(choice)
        let same = choices.filter { name($0) == shown }
        guard same.count > 1, let slot = AccountGroupProjection.slotName(choice, among: same) else { return shown }
        return slot.localizedCaseInsensitiveContains(shown) ? slot : shown + " · " + slot
    }

    func selected(for harness: HarnessKind) -> ProviderConnection? {
        guard let id = selection[harness] else { return nil }
        return connections.first { $0.id == id && $0.harness == harness }
    }

    var claudeDefaultHome: URL {
        ClaudeSubagentTranscriptReader.configDirectory(connection: nil, environment: defaultLoginEnvironment, homeURL: homeURL)
    }

    var codexDefaultHome: URL {
        codexEnvironmentManager?.paths.nativeHomeURL
            ?? CodexEnvironmentPaths.live(environment: defaultLoginEnvironment, homeURL: homeURL).nativeHomeURL
    }

    func isMadeByYardlet(_ connection: ProviderConnection) -> Bool {
        guard let path = connection.homePath else { return false }
        return PathRules.current.isStrictlyInside(Self.folder(URL(filePath: path)), folder: Self.folder(accountsRoot))
    }

    private static func folder(_ url: URL) -> String { ProjectSidebarPresentation.normalizedPath(for: url) }

    func makeAccountHome(for harness: HarnessKind) throws -> URL {
        let home = accountsRoot.appending(path: UUID().uuidString).appending(path: harness.rawValue)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        if harness == .claudeCode { try ClaudeAccountHome.prepareNewHome(home, primary: claudeDefaultHome) }
        return home
    }

    func sharingPlan(for connection: ProviderConnection) -> ClaudeAccountHome.Plan? {
        guard connection.harness == .claudeCode, let path = connection.homePath else { return nil }
        return ClaudeAccountHome.plan(home: URL(filePath: path), primary: claudeDefaultHome)
    }

    func share(_ connection: ProviderConnection, plan: ClaudeAccountHome.Plan) throws {
        guard connection.harness == .claudeCode, let path = connection.homePath else { return }
        try ClaudeAccountHome.apply(plan, home: URL(filePath: path), primary: claudeDefaultHome)
    }

    func findUnsavedAccountHomes() async {
        #if DEBUG
        guard !usesFixtureSnapshots else { return }
        #endif
        let saved = connections
        let defaults: [HarnessKind: URL] = [.claudeCode: claudeDefaultHome, .codex: codexDefaultHome]
        let environment = defaultLoginEnvironment
        let home = AccountHomeDiscovery.searchedHome(homeURL, environment: environment)
        let found = await Task.detached(priority: .utility) {
            AccountHomeDiscovery.find(saved: saved, defaults: defaults, environment: environment, homeURL: home)
        }.value
        let savedPaths = Set(connections.compactMap { $0.homePath.map { Self.folder(URL(filePath: $0)) } })
        discoveredHomes = found.filter { !savedPaths.contains($0.path) }
    }

    func importChoices(for harness: HarnessKind) -> [AccountChoice] {
        choices(for: [harness]).filter(\.canSelect) + discoveredHomes.filter { $0.harness == harness }.map {
            AccountChoice(harness: harness, connection: $0.connection, snapshot: nil,
                          knownLabel: L10n.format("%@ (folder found)", $0.title))
        }
    }

    func saveIfFound(_ connection: ProviderConnection?) throws {
        guard let connection, let found = discoveredHomes.first(where: { $0.connection.id == connection.id }) else { return }
        try add(found)
    }

    @discardableResult
    func add(_ found: DiscoveredAccountHome) throws -> ProviderConnection {
        try save(found.connection)
        return found.connection
    }

    func add(name: String, harness: HarnessKind, home: URL, providerID: String? = nil) throws -> ProviderConnection {
        let connection = ProviderConnection(id: UUID().uuidString, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            harness: harness, providerID: providerID, homePath: home.standardizedFileURL.path, credentialSelector: nil)
        try save(connection)
        return connection
    }

    func save(_ connection: ProviderConnection) throws {
        guard !readFailed else { throw ProviderConnectionError.unreadableStore }
        try connection.validate(for: connection.harness)
        var updated = connections
        if let index = updated.firstIndex(where: { $0.id == connection.id }) {
            updated[index] = connection
        } else {
            updated.append(connection)
        }
        if let fileURL { try Self.write(updated, to: fileURL) }
        connections = updated
        errorMessage = nil
        if let path = connection.homePath.map({ Self.folder(URL(filePath: $0)) }) {
            discoveredHomes.removeAll { $0.harness == connection.harness && $0.path == path }
        }
    }

    private static let signOutArguments: [HarnessKind: [String]] = [
        .claudeCode: ["auth", "logout"], .codex: ["logout"], .grokBuild: ["logout"]
    ]

    @discardableResult
    func remove(_ connection: ProviderConnection) throws -> String? {
        guard !readFailed else { throw ProviderConnectionError.unreadableStore }
        guard connections.contains(where: { $0.id == connection.id }) else { return nil }
        let remaining = connections.filter { $0.id != connection.id }
        if let fileURL { try Self.write(remaining, to: fileURL) }
        let aliases = orderedRegistrationIDs(remaining.filter { $0.harness == connection.harness })
            .filter { duplicateOwners[$0] == connection.id }
        let promoted = aliases.first
        var owners = duplicateOwners
        owners[connection.id] = nil
        for id in aliases { owners[id] = id == promoted ? nil : promoted }
        duplicateOwners = owners
        connections = remaining
        recentRegistrations[connection.harness] = nil
        if !remaining.contains(where: { $0.harness == connection.harness }) {
            registrationChecks.removeValue(forKey: connection.harness)?.task.cancel()
        }
        heldAccountReads.remove(connection.id)
        supersede(connection.id)
        snapshots[connection.id] = nil
        readingStatus[connection.id] = nil
        confirmedAt[connection.id] = nil
        cache.forget(connection.id)
        if selection[connection.harness] == connection.id { selection[connection.harness] = promoted }
        if automaticAssignment.removeValue(forKey: connection.id) != nil { saveAutomaticAssignment() }
        let underway = movesUnderway
        taskMoves = taskMoves.filter { $0.key != connection.id && $0.value.target.id != connection.id }
        if movesUnderway != underway { saveTaskMoves() }
        onRemove?(connection)
        return promoted
    }

    func remove(_ connection: ProviderConnection, runtimeSelections: RuntimeSelectionStore) async throws {
        while duplicateOwners.values.contains(connection.id), let running = runningChecks[connection.id] {
            await running.task.value
        }
        if try remove(connection) != nil {
            await check(defaultsOf: [], savedOf: [connection.harness], policy: .refresh, runtimeSelections: runtimeSelections)
        }
    }

    func taskMoveTargets(for connection: ProviderConnection) -> [ProviderConnection] {
        let source = accountKey(for: connection)
        var duplicates: [ProviderConnection] = []
        var others: [ProviderConnection] = []
        let candidates = (TaskAccountSwitch.defaultAccount(for: connection.harness).map { [$0] } ?? []) + connections
        for target in candidates where canMoveTasks(from: connection, to: target) {
            guard let key = accountKey(for: target) else { continue }
            if key == source { duplicates.append(target) } else { others.append(target) }
        }
        return duplicates + others
    }

    func canMoveTasks(from source: ProviderConnection, to target: ProviderConnection) -> Bool {
        guard !TaskAccountSwitch.isDefault(source), source.id != target.id, source.harness == target.harness,
              duplicateOwners[target.id] == nil, taskMoves[target.id] == nil,
              snapshot(for: target.harness, connection: TaskAccountSwitch.binding(for: target))?.state == .signedIn
        else { return false }
        switch source.harness {
        case .claudeCode:
            return ClaudeConversationStorage.isShared(source, TaskAccountSwitch.binding(for: target),
                                                      environment: defaultLoginEnvironment)
        case .codex:
            guard let from = codexHome(of: source), let to = codexHome(of: target) else { return false }
            return !Project.isSamePath(from, to)
        default:
            return false
        }
    }

    private func codexHome(of connection: ProviderConnection) -> URL? {
        guard let binding = TaskAccountSwitch.binding(for: connection) else { return codexDefaultHome.resolvingSymlinksInPath() }
        guard (try? binding.validate(for: .codex)) != nil, let path = binding.homePath else { return nil }
        return URL(filePath: path).resolvingSymlinksInPath()
    }

    func accountKey(for connection: ProviderConnection) -> String? {
        let reading = snapshot(for: connection.harness, connection: TaskAccountSwitch.binding(for: connection))
        if let key = AccountIdentityProjection.accountKey(snapshot: reading) { return key }
        let last = cache.entries[connection.id]?.knownAccount
        return AccountIdentityProjection.accountKey(label: last?.label, organization: last?.organization)
    }

    func isSameAccount(_ reported: HarnessAccountBroker.ClaudeAccountIdentity?, as connection: ProviderConnection) -> Bool {
        let reading = snapshot(for: connection.harness, connection: TaskAccountSwitch.binding(for: connection))
        guard let reported, let account = AccountIdentityProjection.accountKey(snapshot: reading) else {
            return false
        }
        return AccountIdentityProjection.accountKey(label: reported.displayLabel,
                                                    organization: reported.groupingOrganization) == account
    }

    func beginTaskMove(from source: ProviderConnection, to target: ProviderConnection, expectedAccount: String) {
        noteTaskMove(AccountTaskMove(target: target, isConfirmed: true, expectedAccount: expectedAccount), for: source.id)
        if selection[source.harness] == source.id { selection[source.harness] = TaskAccountSwitch.binding(for: target)?.id }
    }

    func noteTaskMove(_ move: AccountTaskMove, for connectionID: String) {
        guard taskMoves[connectionID] != move, connections.contains(where: { $0.id == connectionID }) else { return }
        let underway = movesUnderway
        taskMoves[connectionID] = move
        if movesUnderway != underway {
            recentRegistrations[move.target.harness] = nil
            saveTaskMoves()
        }
    }

    func isMovingAway(_ connection: ProviderConnection) -> Bool { taskMoves[connection.id]?.isUnderway == true }

    func startConnection(_ connection: ProviderConnection?) -> ProviderConnection? {
        guard let connection else { return nil }
        let move = taskMoves[connection.id]
        let target = move.flatMap { $0.isUnderway ? $0.target : nil } ?? connection
        guard !TaskAccountSwitch.isDefault(target) else { return nil }
        guard let owner = duplicateOwners[target.id] else { return target }
        return connections.first { $0.id == owner && $0.harness == target.harness }
    }

    private var movesUnderway: [String: [String: String]] {
        taskMoves.filter(\.value.isUnderway).mapValues { ["target": $0.target.id, "account": $0.expectedAccount].compactMapValues { $0 } }
    }

    private func saveTaskMoves() {
        guard !readFailed else { return }
        let underway = movesUnderway
        if underway.isEmpty { defaults?.removeObject(forKey: Self.taskMovesKey) }
        else { defaults?.set(underway, forKey: Self.taskMovesKey) }
    }

    private func restoreTaskMoves() {
        guard !readFailed, let saved = defaults?.dictionary(forKey: Self.taskMovesKey) else { return }
        for (id, value) in saved {
            let move = value as? [String: String]
            guard let source = connections.first(where: { $0.id == id }),
                  let targetID = move?["target"] ?? value as? String,
                  let target = connections.first(where: { $0.id == targetID })
                      ?? TaskAccountSwitch.defaultAccount(for: source.harness).flatMap({ $0.id == targetID ? $0 : nil })
            else { continue }
            let expected = move?["account"] ?? accountKey(for: source)
            taskMoves[id] = AccountTaskMove(target: target, isConfirmed: true, expectedAccount: expected)
        }
        if taskMoves.count != saved.count { saveTaskMoves() }
    }

    func keepsConversationsInDefaultFolder(_ connection: ProviderConnection) -> Bool {
        connection.harness == .claudeCode
            && ClaudeConversationStorage.isShared(connection, nil, environment: defaultLoginEnvironment)
    }

    func canSignOutAndDelete(_ connection: ProviderConnection) -> Bool {
        guard duplicateOwners[connection.id] == nil, !duplicateOwners.values.contains(connection.id),
              !heldAccountReads.contains(connection.id), Self.signOutArguments[connection.harness] != nil, isMadeByYardlet(connection),
              let path = connection.homePath else { return false }
        let relative = PathRules.current.relativePath(of: Self.folder(URL(filePath: path)), in: Self.folder(accountsRoot))
        return relative?.split(separator: "/").count == 2
    }

    func signOutAndDeleteOnce(_ connection: ProviderConnection, runtimeSelections: RuntimeSelectionStore) async throws -> Bool {
        guard connections.contains(connection), deletions.begin(connection) else { return false }
        defer { deletions.end(connection) }
        await inspectRegistrations(for: connection.harness, runtimeSelections: runtimeSelections)
        try await signOutAndDelete(connection, executableURL: runtimeSelections.selectedURL(for: connection.harness))
        return true
    }

    func signOutAndDelete(_ connection: ProviderConnection, executableURL: URL?) async throws {
        guard canSignOutAndDelete(connection), let path = connection.homePath,
              let arguments = Self.signOutArguments[connection.harness] else { throw ProviderConnectionError.invalidBinding }
        guard let executableURL,
              let result = try? await AccountCommandRunner.run(executableURL: executableURL, arguments: arguments,
                  environment: RuntimeProcessEnvironment.accountCommand(for: connection.harness, connection: connection), timeout: .seconds(30)),
              result.exitCode == 0 else { throw ProviderConnectionError.signOutFailed(connection.harness.displayName) }
        guard connections.contains(connection), canSignOutAndDelete(connection) else { throw ProviderConnectionError.invalidBinding }
        try remove(connection)
        let home = URL(filePath: path)
        try ClaudeAccountHome.unlinkShared(home: home)
        try await moveToTrash(home.deletingLastPathComponent())
    }

    private static func write(_ connections: [ProviderConnection], to fileURL: URL) throws {
        try StateFile.write(JSONEncoder().encode(connections), to: fileURL, isPrivate: true)
    }

    func publish(_ snapshot: HarnessAccountSnapshot, for connection: ProviderConnection) {
        supersede(connection.id)
        apply(snapshot, for: connection)
    }

    private func apply(_ snapshot: HarnessAccountSnapshot, for connection: ProviderConnection, rechecksSubscription: Bool = false) {
        let before = snapshots[connection.id]?.state
        snapshots[connection.id] = accept(snapshot, key: connection.id, current: snapshots[connection.id],
                                          rechecksSubscription: rechecksSubscription)
        announceSignIn(of: connection, harness: connection.harness, before: before, reading: snapshots[connection.id])
    }

    func recordSubscriptionPayment(required: Bool, for connection: ProviderConnection?) {
        if let connection, !connections.contains(where: { $0.id == connection.id }) { return }
        let key = connection?.id ?? AccountChoice.nativeID(for: .claudeCode)
        let current = snapshot(for: .claudeCode, connection: connection)
        if required { supersede(key) }
        guard (current?.state == .paymentRequired) != required else { return }
        let known = cache.entries[key]?.knownAccount
        var reading = current ?? HarnessAccountSnapshot(id: key, harness: .claudeCode, providerID: nil,
            state: .signedIn, accountLabel: nil, detail: "", credentialOwner: HarnessKind.claudeCode.displayName,
            checkedAt: Date(), usage: [], canLogin: false, canLogout: false)
        if reading.accountLabel == nil {
            reading.accountLabel = known?.label
            reading.accountOrganization = known?.organization
        }
        reading.state = required ? .paymentRequired : .signedIn
        reading.detail = required ? reading.state.displayName : ProviderSignIn.signedInDetail(.claudeCode)
        if !required { supersede(key) }
        if let connection { apply(reading, for: connection, rechecksSubscription: true) }
        else { applyDefault(reading, rechecksSubscription: true) }
    }

    func recordRateLimit(_ limit: HarnessRateLimit, for connection: ProviderConnection?) {
        if let connection {
            guard connection.harness == .claudeCode, let snapshot = snapshots[connection.id] else { return }
            let usage = ClaudeUsageProbe.usage(snapshot.usage, updatedBy: limit)
            guard usage != snapshot.usage else { return }
            snapshots[connection.id] = snapshot.replacingUsage(usage)
            cache.remember(snapshot.replacingUsage(usage), key: connection.id)
        } else if let snapshot = defaultSnapshots[.claudeCode] {
            let usage = ClaudeUsageProbe.usage(snapshot.usage, updatedBy: limit)
            guard usage != snapshot.usage else { return }
            defaultSnapshots[.claudeCode] = snapshot.replacingUsage(usage)
            cache.remember(snapshot.replacingUsage(usage), key: AccountSnapshotCache.defaultKey(for: .claudeCode))
        }
    }

    func isInAutomaticAssignment(_ choice: AccountChoice) -> Bool {
        guard duplicateOwners[choice.id] == nil, !heldAccountReads.contains(choice.id), Self.allowsAutomaticAssignment(choice.harness) else { return false }
        return automaticAssignment[choice.id] ?? isInAutomaticAssignmentByDefault(choice)
    }

    static func allowsAutomaticAssignment(_ harness: HarnessKind) -> Bool {
        HarnessConnectionCapabilities.capabilities(for: harness).allowsAutomaticAssignment
    }

    func isInAutomaticAssignmentByDefault(_ choice: AccountChoice) -> Bool {
        sharesConversationsWithDefaultLogin(choice)
    }

    func sharesConversationsWithDefaultLogin(_ choice: AccountChoice) -> Bool {
        if isRemoteStore { return automaticAssignment[choice.id] ?? (choice.connection == nil) }
        return TaskAccountSwitch.sharesConversations(choice.connection, nil, harness: choice.harness,
                                                     environment: defaultLoginEnvironment)
    }

    func setInAutomaticAssignment(_ included: Bool, for choice: AccountChoice) {
        guard duplicateOwners[choice.id] == nil, !heldAccountReads.contains(choice.id), Self.allowsAutomaticAssignment(choice.harness) else { return }
        if let onRemoteSetAutomaticAssignment {
            onRemoteSetAutomaticAssignment(choice, included)
            return
        }
        automaticAssignment[choice.id] = included == isInAutomaticAssignmentByDefault(choice) ? nil : included
        saveAutomaticAssignment()
    }

    private func saveAutomaticAssignment() {
        if automaticAssignment.isEmpty {
            defaults?.removeObject(forKey: Self.automaticAssignmentKey)
        } else {
            defaults?.set(automaticAssignment, forKey: Self.automaticAssignmentKey)
        }
    }

    private func forgetBarredAssignmentAnswers() {
        let barred = Set(HarnessCatalog.builtIns.map(\.id).filter { !Self.allowsAutomaticAssignment($0) }
            .map(AccountChoice.nativeID(for:)))
            .union(connections.filter { !Self.allowsAutomaticAssignment($0.harness) }.map(\.id))
        guard automaticAssignment.keys.contains(where: barred.contains) else { return }
        automaticAssignment = automaticAssignment.filter { !barred.contains($0.key) }
        saveAutomaticAssignment()
    }

    func offersAutomaticNewTaskAccount(for harness: HarnessKind) -> Bool {
        picksNewTaskAccount
            && choices(for: [harness]).filter { $0.canSelect && isInAutomaticAssignment($0) }.count > 1
    }

    func startsNewTasksAutomatically(for harness: HarnessKind) -> Bool {
        offersAutomaticNewTaskAccount(for: harness) && !chosenNewTaskAccounts.contains(harness)
    }

    func canStartNewTask(on harness: HarnessKind) -> Bool {
        startsNewTasksAutomatically(for: harness)
            || choices(for: [harness]).first { $0.connection?.id == selection[harness] }?.canSelect == true
    }

    func chooseAutomaticNewTaskAccount(for harness: HarnessKind) {
        if let onRemoteChooseAutomatic {
            onRemoteChooseAutomatic(harness)
            return
        }
        setChosenNewTaskAccount(false, for: harness)
    }

    func setPicksNewTaskAccount(_ picks: Bool) {
        if let onRemoteSetPicksNewTaskAccount {
            onRemoteSetPicksNewTaskAccount(picks)
            return
        }
        picksNewTaskAccount = picks
        if picks {
            defaults?.removeObject(forKey: Self.picksNewTaskAccountKey)
        } else {
            defaults?.set(false, forKey: Self.picksNewTaskAccountKey)
            for harness in chosenNewTaskAccounts { setChosenNewTaskAccount(false, for: harness) }
        }
    }

    private func setChosenNewTaskAccount(_ chosen: Bool, for harness: HarnessKind) {
        guard chosen != chosenNewTaskAccounts.contains(harness) else { return }
        if chosen { chosenNewTaskAccounts.insert(harness) } else { chosenNewTaskAccounts.remove(harness) }
        if chosenNewTaskAccounts.isEmpty {
            defaults?.removeObject(forKey: Self.chosenNewTaskAccountsKey)
        } else {
            defaults?.set(chosenNewTaskAccounts.map(\.rawValue).sorted(), forKey: Self.chosenNewTaskAccountsKey)
        }
    }

    func remainingFraction(for connection: ProviderConnection) -> Double? {
        snapshot(for: connection.harness, connection: TaskAccountSwitch.binding(for: connection))
            .flatMap(Self.remainingFraction)
    }

    nonisolated static func remainingFraction(_ snapshot: HarnessAccountSnapshot) -> Double? {
        snapshot.usage.filter { $0.evidence == .exactQuota }
            .compactMap { $0.usedFraction.map { max(0, 1 - $0) } }.min()
    }

    func publishDefaults(_ values: [HarnessAccountSnapshot]) {
        for value in values { finishRead(beginRead(ofDefault: value.harness), with: value) }
    }

    func beginRead(ofDefault harness: HarnessKind) -> AccountReadToken {
        let key = AccountSnapshotCache.defaultKey(for: harness)
        return AccountReadToken(key: key, generation: supersede(key))
    }

    func isLatest(_ token: AccountReadToken) -> Bool { generations[token.key] == token.generation }

    @discardableResult
    func finishRead(_ token: AccountReadToken, with snapshot: HarnessAccountSnapshot) -> Bool {
        guard isLatest(token), token.key == AccountSnapshotCache.defaultKey(for: snapshot.harness) else { return false }
        applyDefault(snapshot)
        return true
    }

    private func applyDefault(_ snapshot: HarnessAccountSnapshot, rechecksSubscription: Bool = false) {
        let key = AccountSnapshotCache.defaultKey(for: snapshot.harness)
        let before = defaultSnapshots[snapshot.harness]?.state
        defaultSnapshots[snapshot.harness] = accept(snapshot, key: key, current: defaultSnapshots[snapshot.harness],
                                                    rechecksSubscription: rechecksSubscription)
        announceSignIn(of: nil, harness: snapshot.harness, before: before, reading: defaultSnapshots[snapshot.harness])
    }

    private func announceSignIn(of connection: ProviderConnection?, harness: HarnessKind,
                                before: AccountAuthState?, reading: HarnessAccountSnapshot?) {
        guard reading?.state == .signedIn || reading?.state == .paymentRequired else { return }
        replaceSignedOutDefaultSelection(for: harness)
        guard reading?.state == .signedIn, before != .signedIn else { return }
        guard before != .paymentRequired else {
            onSubscriptionPaid?(harness, connection)
            return
        }
        onSignedIn?(harness, connection, before == nil)
    }

    @discardableResult
    private func supersede(_ key: String) -> Int {
        let generation = (generations[key] ?? 0) + 1
        generations[key] = generation
        if runningChecks.removeValue(forKey: key) != nil {
            checkingKeys.remove(key)
        }
        return generation
    }

    func choices(for harnesses: [HarnessKind], includingMoving: Bool = false) -> [AccountChoice] {
        AccountChoiceProjection.choices(harnesses: harnesses,
            connections: includingMoving ? connections : connections.filter { !isMovingAway($0) && duplicateOwners[$0.id] == nil },
            defaults: defaultSnapshots, snapshots: snapshots, knownAccounts: knownAccounts).map(markRegistration)
    }

    func defaultImportChoice(for harness: HarnessKind) -> AccountChoice? {
        let accounts = choices(for: [harness]).filter(\.canSelect)
        return accounts.first { $0.connection?.id == selection[harness] } ?? accounts.first
    }

    func alternative(to limit: PlanLimit, for harness: HarnessKind) -> AccountChoice? {
        choices(for: [harness]).first {
            $0.id != limit.accountID && $0.canSelect && $0.snapshot?.state == .signedIn
                && AccountRouting.headroom(of: $0.quotas, model: limit.model, now: Date())?.isUsedUp != true
        }
    }

    func choose(_ choice: AccountChoice) {
        guard duplicateOwners[choice.id] == nil, choice.canSelect, !(choice.connection.map(isMovingAway) ?? false) else { return }
        if let onRemoteChoose {
            onRemoteChoose(choice)
            return
        }
        if offersAutomaticNewTaskAccount(for: choice.harness) { setChosenNewTaskAccount(true, for: choice.harness) }
        selection[choice.harness] = choice.connection?.id
    }

    @_optimize(none)
    func applyRemoteAccounts(_ remoteAccounts: [RemoteAccount], picksNewTaskAccount: Bool) {
        isRemoteStore = true
        var savedConnections: [ProviderConnection] = []
        var defaultsByHarness: [HarnessKind: HarnessAccountSnapshot] = [:]
        var savedSnapshots: [String: HarnessAccountSnapshot] = [:]
        var statuses: [String: AccountReadingStatus] = [:]
        var checking: Set<String> = []
        var assignment: [String: Bool] = [:]
        var selectedByHarness: [HarnessKind: String] = [:]
        var concreteChosenHarnesses: Set<HarnessKind> = []
        var knownAccounts: [String: RememberedAccount] = [:]

        for remote in remoteAccounts {
            guard let harnessRaw = remote.harness,
                  let harness = HarnessCatalog.descriptor(for: HarnessKind(rawValue: harnessRaw))?.id else { continue }
            let defaultKey = AccountSnapshotCache.defaultKey(for: harness)
            let isDefault = remote.id == defaultKey && remote.connectionName == nil
            let snapshot: HarnessAccountSnapshot?
            if let remoteState = remote.state, let state = AccountAuthState(rawValue: remoteState.rawValue) {
                let usage = remote.usage.enumerated().map { index, window in
                    AccountUsageMetric(
                        id: String(index),
                        label: window.label,
                        usedFraction: window.usedPercent.map { Double($0) / 100 },
                        detail: window.detail ?? "",
                        resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                        evidence: window.evidence.flatMap(UsageEvidenceKind.init(rawValue:)) ?? .exactQuota
                    )
                }
                snapshot = HarnessAccountSnapshot(
                    id: remote.id,
                    harness: harness,
                    providerID: remote.providerId,
                    state: state,
                    accountLabel: state == .signedIn || state == .paymentRequired ? remote.name : nil,
                    accountOrganization: remote.organization,
                    accountPlan: remote.plan,
                    detail: remote.detail ?? "",
                    credentialOwner: remote.credentialOwner ?? "",
                    checkedAt: remote.checkedAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? .distantPast,
                    usage: usage,
                    canLogin: false,
                    canLogout: false
                )
            } else {
                snapshot = nil
            }
            knownAccounts[remote.id] = RememberedAccount(label: remote.lastAccount,
                                                         organization: remote.lastAccountOrganization)
                ?? (snapshot == nil ? RememberedAccount(label: remote.name, organization: remote.organization) : nil)
            if isDefault {
                if let snapshot { defaultsByHarness[harness] = snapshot }
            } else {
                let connection = ProviderConnection(
                    id: remote.id,
                    name: remote.connectionName ?? remote.name,
                    harness: harness,
                    providerID: remote.providerId,
                    homePath: nil,
                    credentialSelector: nil
                )
                savedConnections.append(connection)
                if let snapshot { savedSnapshots[remote.id] = snapshot }
                if remote.defaultSelected == true || (remote.defaultSelected == nil && remote.current == true) {
                    selectedByHarness[harness] = remote.id
                }
            }
            if remote.current == true {
                concreteChosenHarnesses.insert(harness)
            }
            if let statusRaw = remote.readingStatus, let status = AccountReadingStatus(rawValue: statusRaw) {
                statuses[remote.id] = status
            } else if snapshot != nil {
                statuses[remote.id] = .current
            }
            if remote.checking == true { checking.insert(remote.id) }
            assignment[remote.id] = remote.automaticAssignment ?? isDefault
        }

        let claimed = remoteAccounts.reduce(into: [String: String]()) { $0[$1.id] = $1.duplicateOf }
        let harnessByID = savedConnections.reduce(into: [String: HarnessKind]()) { $0[$1.id] = $1.harness }
        duplicateOwners = claimed.filter { id, owner in
            guard let harness = harnessByID[id], id != owner, claimed[owner] == nil else { return false }
            return owner == AccountChoice.nativeID(for: harness) || harnessByID[owner] == harness
        }
        remoteKnownAccounts = knownAccounts
        connections = savedConnections
        defaultSnapshots = defaultsByHarness
        snapshots = savedSnapshots
        readingStatus = statuses
        checkingKeys = checking
        automaticAssignment = assignment
        self.picksNewTaskAccount = picksNewTaskAccount
        selection = selectedByHarness
        chosenNewTaskAccounts = concreteChosenHarnesses
    }

    func checkNewTaskAccounts(for harness: HarnessKind, runtimeSelections: RuntimeSelectionStore) async {
        if startsNewTasksAutomatically(for: harness) {
            await check(defaultsOf: [harness], savedOf: [harness], runtimeSelections: runtimeSelections)
            return
        }
        await check(defaultsOf: [harness], savedOf: [], runtimeSelections: runtimeSelections)
        let state = snapshot(for: harness, connection: selected(for: harness))?.state
        if state == .paymentRequired || (selection[harness] == nil && state == .signedOut), !connections(for: harness).isEmpty {
            await check(defaultsOf: [], savedOf: [harness], runtimeSelections: runtimeSelections)
        }
    }

    private func markRegistration(_ choice: AccountChoice) -> AccountChoice {
        var choice = choice
        choice.duplicateOf = duplicateOwners[choice.id]
        if let owner = choice.duplicateOf {
            let reading = owner == AccountChoice.nativeID(for: choice.harness) ? defaultSnapshots[choice.harness] : snapshots[owner]
            if let reading { choice.snapshot = reading }
        }
        return choice
    }

    private func orderedRegistrationIDs(_ accounts: [ProviderConnection]) -> [String] {
        let destinations = Set(taskMoves.values.filter(\.isUnderway).map { $0.target.id })
        let ids = accounts.map(\.id)
        return ids.filter(destinations.contains) + ids.filter { !destinations.contains($0) }
    }

    func inspectRegistrations(for harness: HarnessKind, runtimeSelections: RuntimeSelectionStore, restart: Bool = false, useRecent: Bool = false) async {
        guard !isRemoteStore else { return }
        #if DEBUG
        guard !usesFixtureSnapshots else { return }
        #endif
        let accounts = connections(for: harness)
        guard !accounts.isEmpty else {
            registrationChecks.removeValue(forKey: harness)?.task.cancel()
            recentRegistrations[harness] = nil
            return
        }
        let executable = runtimeSelections.selectedURL(for: harness)
        if useRecent, registrationChecks[harness] == nil, let last = recentRegistrations[harness],
           last.accounts == accounts, last.runtime == executable, Date().timeIntervalSince(last.at) < Self.freshnessInterval { return }
        let check: RegistrationCheck
        if !restart, let running = registrationChecks[harness], running.accounts == accounts, running.executable == executable {
            check = running
        } else {
            let loader = registrationLoader
            let simulated = defaultLoader != nil || connectionLoader != nil
            let manager = codexEnvironmentManager
            let home = homeURL
            let environment = defaultLoginEnvironment
            let task = Task {
                await AccountRegistration.read(harness: harness, accounts: accounts, executable: executable,
                    loader: loader, simulated: simulated, manager: manager, home: home, environment: environment)
            }
            check = RegistrationCheck(id: UUID(), accounts: accounts, executable: executable, task: task)
            registrationChecks[harness] = check
        }
        let readings = await check.task.value
        if let latest = registrationChecks[harness], latest.id != check.id || connections(for: harness) != accounts
            || runtimeSelections.selectedURL(for: harness) != executable {
            await inspectRegistrations(for: harness, runtimeSelections: runtimeSelections)
            return
        }
        guard registrationChecks[harness]?.id == check.id else { return }
        registrationChecks[harness] = nil
        recentRegistrations[harness] = (accounts, executable, Date())
        let ids = [AccountChoice.nativeID(for: harness)] + orderedRegistrationIDs(accounts)
        let owners = AccountRegistration.owners(ids.compactMap { id in readings[id].map { (id, $0) } })
        let keys = Set(ids)
        let updated = duplicateOwners.filter { !keys.contains($0.key) }.merging(owners) { _, new in new }
        if updated != duplicateOwners {
            duplicateOwners = updated
            if let id = selection[harness], let owner = owners[id] {
                selection[harness] = owner == ids[0] ? nil : owner
            }
        }
        heldAccountReads.subtract(keys)
        if harness == .codex || harness == .claudeCode {
            let defaultUnverified = readings[ids[0]] == .unverified
            for id in ids.dropFirst() where owners[id] == nil && readings[id] != .independent {
                if defaultUnverified || readings[id] == .unverified { heldAccountReads.insert(id) }
            }
        }
    }

    func check(defaultsOf defaultHarnesses: [HarnessKind]? = nil, savedOf savedHarnesses: [HarnessKind]? = nil,
               connectionIDs: Set<String>? = nil, policy: AccountCheckPolicy = .ifStale,
               rechecksSubscription: Bool = false, runtimeSelections: RuntimeSelectionStore) async {
        if let onRemoteCheck {
            let catalog = HarnessCatalog.builtIns.map(\.id)
            let harnesses = Set(defaultHarnesses ?? catalog).union(savedHarnesses ?? catalog)
            await onRemoteCheck(harnesses, policy)
            return
        }
        #if DEBUG
        guard !usesFixtureSnapshots else { return }
        #endif
        let catalog = HarnessCatalog.builtIns.map(\.id)
        let defaults = defaultHarnesses ?? catalog
        let saved = Set(savedHarnesses ?? catalog)
        await withTaskGroup(of: Void.self) { group in
            for harness in Set(defaults).union(saved) {
                group.addTask {
                    await self.checkAccounts(for: harness, checksDefault: defaults.contains(harness),
                        checksSaved: saved.contains(harness), connectionIDs: connectionIDs, policy: policy,
                        rechecksSubscription: rechecksSubscription, runtimeSelections: runtimeSelections)
                }
            }
        }
    }

    private func checkAccounts(for harness: HarnessKind, checksDefault: Bool, checksSaved: Bool,
                               connectionIDs: Set<String>?, policy: AccountCheckPolicy,
                               rechecksSubscription: Bool, runtimeSelections: RuntimeSelectionStore) async {
        let saved = checksSaved ? connections(for: harness).filter { connectionIDs?.contains($0.id) ?? true } : []
        let keys = (checksDefault ? [AccountChoice.nativeID(for: harness)] : []) + saved.map(\.id)
        let age: TimeInterval? = switch policy {
        case .ifStale: Self.freshnessInterval
        case let .ifOlderThan(interval): interval
        case .refresh, .restart: nil
        }
        let reuse = age.map { interval in
            !rechecksSubscription && keys.allSatisfy { duplicateOwners[$0] != nil || isFresh($0, within: interval) }
        } ?? false
        await inspectRegistrations(for: harness, runtimeSelections: runtimeSelections, restart: policy == .restart, useRecent: reuse)
        let finishing = connections(for: harness).filter { duplicateOwners[$0.id] != nil }.compactMap { runningChecks[$0.id]?.task }
        for task in finishing { await task.value }
        var running: [Task<Void, Never>] = []
        if checksDefault, let descriptor = HarnessCatalog.descriptor(for: harness) {
            let retry = rechecksSubscription && needsSubscriptionRecheck(for: harness, connection: nil)
            let task = schedule(AccountSnapshotCache.defaultKey(for: harness), policy: retry ? .restart : policy) { isLatest in
                let executable = runtimeSelections.selectedURL(for: harness)
                let snapshot = await self.readDefault(descriptor, executableURL: executable)
                guard isLatest(), runtimeSelections.selectedURL(for: harness) == executable else { return }
                self.applyDefault(snapshot, rechecksSubscription: retry && snapshot.provesPaidSubscription(afterSignIn: policy == .restart))
            }
            if let task { running.append(task) }
        }
        for connection in saved where connections.contains(connection) && duplicateOwners[connection.id] == nil {
            let retry = rechecksSubscription && needsSubscriptionRecheck(for: connection.harness, connection: connection)
            let task = schedule(connection.id, policy: retry ? .restart : policy) { isLatest in
                guard isLatest(), self.duplicateOwners[connection.id] == nil else { return }
                let value = await self.read(connection, executableURL: runtimeSelections.selectedURL(for: connection.harness),
                                            statusOnly: self.heldAccountReads.contains(connection.id))
                guard isLatest(), self.connections.contains(connection) else { return }
                self.apply(value, for: connection, rechecksSubscription: retry && value.provesPaidSubscription(afterSignIn: policy == .restart))
            }
            if let task { running.append(task) }
        }
        for task in running { await task.value }
        replaceSignedOutDefaultSelection(for: harness)
    }

    private func schedule(_ key: String, policy: AccountCheckPolicy,
                          work: @escaping @MainActor (_ isLatest: @escaping @MainActor () -> Bool) async -> Void)
        -> Task<Void, Never>? {
        if policy != .restart, let running = runningChecks[key] { return running.task }
        switch policy {
        case .ifStale where isFresh(key): return nil
        case let .ifOlderThan(age) where isFresh(key, within: age): return nil
        default: break
        }
        let generation = supersede(key)
        checkingKeys.insert(key)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await work { [weak self] in self?.generations[key] == generation }
            guard let running = self.runningChecks[key], running.generation == generation else { return }
            self.runningChecks[key] = nil
            self.checkingKeys.remove(key)
        }
        runningChecks[key] = RunningCheck(generation: generation, task: task)
        return task
    }

    func readDefault(_ descriptor: HarnessDescriptor, executableURL: URL?,
                     connection: ProviderConnection? = nil, authOnly: Bool = false) async -> HarnessAccountSnapshot {
        if let defaultLoader { return await defaultLoader(descriptor, executableURL) }
        let broker = connection.map { HarnessAccountBroker(connection: $0) }
            ?? HarnessAccountBroker(codexEnvironmentManager: codexEnvironmentManager)
        if authOnly, descriptor.id == .antigravityCLI, let executableURL {
            return await broker.antigravityAuthSnapshot(descriptor: descriptor, executableURL: executableURL)
        }
        return await broker.snapshot(for: descriptor, executableURL: executableURL)
    }

    func verifyAntigravityLogin(_ descriptor: HarnessDescriptor, executableURL: URL,
                                runtimeSelections: RuntimeSelectionStore) async -> Bool {
        while !Task.isCancelled, runtimeSelections.selectedURL(for: descriptor.id) == executableURL {
            let read = beginRead(ofDefault: descriptor.id)
            let auth = await readDefault(descriptor, executableURL: executableURL, authOnly: true)
            guard !Task.isCancelled, runtimeSelections.selectedURL(for: descriptor.id) == executableURL else { break }
            guard finishRead(read, with: auth) else { continue }
            guard auth.state == .signedIn else { return false }
            refreshAntigravityUsage(auth, executableURL: executableURL, runtimeSelections: runtimeSelections)
            return true
        }
        return false
    }

    func refreshAntigravityUsage(_ auth: HarnessAccountSnapshot, executableURL: URL,
                                 runtimeSelections: RuntimeSelectionStore) {
        guard defaultLoader == nil else { return }
        _ = schedule(AccountSnapshotCache.defaultKey(for: auth.harness), policy: .restart) { isLatest in
            let usage = await HarnessAccountBroker().antigravityUsage(executableURL: executableURL)
            guard isLatest(), runtimeSelections.selectedURL(for: auth.harness) == executableURL else { return }
            self.applyDefault(auth.replacingUsage(usage))
        }
    }

    private func read(_ connection: ProviderConnection, executableURL: URL?, statusOnly: Bool) async -> HarnessAccountSnapshot {
        if let connectionLoader, !statusOnly { return await connectionLoader(connection, executableURL) }
        if connection.harness == .claudeCode, isMadeByYardlet(connection), let plan = sharingPlan(for: connection),
           plan.hasChanges, plan.sharesConversations {
            try? share(connection, plan: plan)
        }
        return await ProviderConnectionService.snapshot(connection, executableURL: executableURL, statusOnly: statusOnly)
    }

    func startLiveUpdates(runtimeSelections: RuntimeSelectionStore) async {
        liveUpdateClients += 1
        #if DEBUG
        guard !usesFixtureSnapshots else { return }
        #endif
        guard liveBroker == nil, defaultLoader == nil,
              let executable = runtimeSelections.selectedURL(for: .codex) else { return }
        let broker = HarnessAccountBroker(codexEnvironmentManager: codexEnvironmentManager)
        liveBroker = broker
        do {
            let stream = try await broker.startCodexAccountUpdates(executableURL: executable)
            guard liveUpdateClients > 0, liveBroker === broker else {
                await broker.stopCodexAccountUpdates()
                return
            }
            liveUpdates = Task { @MainActor [weak self] in
                for await snapshot in stream {
                    guard !Task.isCancelled else { break }
                    self?.publishDefaults([snapshot])
                }
            }
        } catch {
            if liveBroker === broker { liveBroker = nil }
        }
    }

    func stopLiveUpdates() async {
        liveUpdateClients = max(0, liveUpdateClients - 1)
        guard liveUpdateClients == 0 else { return }
        liveUpdates?.cancel()
        liveUpdates = nil
        let broker = liveBroker
        liveBroker = nil
        await broker?.stopCodexAccountUpdates()
    }

    func snapshot(for harness: HarnessKind, connection: ProviderConnection?) -> HarnessAccountSnapshot? {
        connection.map { snapshots[$0.id] } ?? defaultSnapshots[harness]
    }

    func needsSubscriptionRecheck(for harness: HarnessKind, connection: ProviderConnection?) -> Bool {
        let key = connection?.id ?? AccountSnapshotCache.defaultKey(for: harness)
        return snapshot(for: harness, connection: connection)?.state == .paymentRequired || cache.entries[key]?.state == .paymentRequired
    }

    func railAccount(for harness: HarnessKind, connection: ProviderConnection?) -> SessionRailAccount {
        SessionRailAccount(choice: choice(for: harness, connection: connection),
                           among: choices(for: [harness], includingMoving: true))
    }

    func choice(for harness: HarnessKind, connection: ProviderConnection?) -> AccountChoice {
        let saved = connection.map { connection in connections.first { $0.id == connection.id } ?? connection }
        return markRegistration(AccountChoice(harness: harness, connection: saved,
            snapshot: snapshot(for: harness, connection: saved),
            known: knownAccounts[saved?.id ?? AccountChoice.nativeID(for: harness)]))
    }

    func check(_ choice: AccountChoice, policy: AccountCheckPolicy = .ifStale, rechecksSubscription: Bool = false,
               runtimeSelections: RuntimeSelectionStore) async {
        await check(defaultsOf: choice.connection == nil ? [choice.harness] : [],
            savedOf: choice.connection == nil ? [] : [choice.harness],
            connectionIDs: Set(choice.connection.map { [$0.id] } ?? []), policy: policy,
            rechecksSubscription: rechecksSubscription, runtimeSelections: runtimeSelections)
    }

    func useUsageReset(_ choice: AccountChoice, runtimeSelections: RuntimeSelectionStore) async {
        if choice.connection != nil { await inspectRegistrations(for: choice.harness, runtimeSelections: runtimeSelections) }
        let key = choice.id
        guard duplicateOwners[key] == nil, !heldAccountReads.contains(key), usageResetStates[key] != .using else { return }
        usageResetStates[key] = .using
        let attemptID = unansweredResetAttempts[key] ?? UUID().uuidString
        unansweredResetAttempts[key] = attemptID
        let current = self.choice(for: choice.harness, connection: choice.connection)
        let before = current.snapshot?.usageResets
        do {
            let outcome: AccountUsageResetOutcome
            if let usageResetRunner {
                outcome = try await usageResetRunner(current, attemptID, before?.next?.id)
            } else {
                guard let executable = runtimeSelections.selectedURL(for: choice.harness) else {
                    throw AccountUsageResetError.unsupported
                }
                let broker = current.connection.map { HarnessAccountBroker(connection: $0) }
                    ?? HarnessAccountBroker(codexEnvironmentManager: codexEnvironmentManager)
                outcome = try await broker.useUsageReset(harness: choice.harness, executableURL: executable,
                    attemptID: attemptID, resetID: before?.next?.id)
            }
            unansweredResetAttempts[key] = nil
            await check(current, policy: .restart, runtimeSelections: runtimeSelections)
            let after = self.choice(for: choice.harness, connection: choice.connection)
            let left = readingStatus[key] == .current ? after.snapshot?.usageResets?.availableCount
                : before.map { max(0, $0.availableCount - (outcome == .reset ? 1 : 0)) }
            usageResetStates[key] = .answered(outcome, left: left)
        } catch {
            usageResetStates[key] = .failed(error.localizedDescription)
        }
    }

    func dismissUsageReset(for choice: AccountChoice) {
        guard let state = usageResetStates[choice.id], state != .using else { return }
        usageResetStates[choice.id] = nil
    }

    func usageSummary(for connection: ProviderConnection) -> String {
        guard let snapshot = snapshot(for: connection.harness, connection: TaskAccountSwitch.binding(for: connection))
        else { return L10n.string("Not checked") }
        return Self.usageSummary(snapshot)
    }

    static func usageSummary(_ snapshot: HarnessAccountSnapshot) -> String {
        if snapshot.state == .paymentRequired { return snapshot.state.displayName }
        let quota = snapshot.usage.filter { $0.evidence == .exactQuota }
        guard !quota.isEmpty else { return snapshot.state.displayName }
        return quota.map { metric in
            "\(metric.label) · \(metric.detail)"
        }.joined(separator: " · ")
    }

    func replaceSignedOutDefaultSelection(for harness: HarnessKind) {
        let selectedState = snapshot(for: harness, connection: selected(for: harness))?.state
        let needsPayment = selectedState == .paymentRequired
        guard needsPayment || (selection[harness] == nil &&
            (selectedState == .signedOut || (selectedState == .unknown && harness == .claudeCode))) else { return }
        if needsPayment, defaultSnapshots[harness]?.state == .signedIn,
           readingStatus[AccountChoice.nativeID(for: harness)] == .current {
            selection[harness] = nil
            return
        }
        var best: (connection: ProviderConnection, left: Double)?
        for connection in connections(for: harness) where snapshots[connection.id]?.state == .signedIn
            && readingStatus[connection.id] == .current && duplicateOwners[connection.id] == nil && !isMovingAway(connection) {
            let left = snapshots[connection.id]?.usage.filter { $0.evidence == .exactQuota }
                .compactMap { $0.usedFraction.map { 1 - $0 } }.min() ?? 1
            if best == nil || left > best!.left { best = (connection, left) }
        }
        if let best { selection[harness] = best.connection.id }
    }
}
