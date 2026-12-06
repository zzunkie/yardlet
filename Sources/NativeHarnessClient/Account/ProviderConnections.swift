import Foundation
import Observation
import YardletRemote

/// A model access route is a capability of a harness, not a classification of its vendor.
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
    /// Whether Yardlet may choose among the harness's accounts by itself: automatic assignment, the
    /// Automatic new-task account and moving tasks to an account with room. Antigravity's consumer terms
    /// don't support automated account rotation, so its tasks start only on the account the person chose.
    let allowsAutomaticAssignment: Bool

    static func capabilities(for harness: HarnessKind) -> Self {
        let external: Set<HarnessKind> = [.pi, .openCode, .hermes]
        // Each keeps its login and history in a folder its CLI officially moves (`environment`). A
        // CLI whose login sits in one fixed Keychain item (Cursor Agent, Antigravity CLI) cannot.
        let separate: Set<HarnessKind> = [.codex, .claudeCode, .pi, .openCode, .hermes, .kimiCode, .grokBuild]
        return Self(
            access: external.contains(harness) ? .externalProvider
                : [.codex, .claudeCode].contains(harness) ? .configuredProvider : .includedService,
            supportsSeparateHome: separate.contains(harness),
            allowsAutomaticAssignment: harness != .antigravityCLI
        )
    }
}

/// Contains only routing metadata. OAuth sessions and secrets remain in the owner's store.
/// Store this binding with the provider session ID; never look up a global "current account"
/// while resuming a saved task.
struct ProviderConnection: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    let harness: HarnessKind
    let providerID: String?
    let homePath: String?
    /// One account inside a credential store shared by several. No built-in harness selects an
    /// account this way now, so a connection carrying one is not valid; the field stays so a saved
    /// task's connection is written back as it was read.
    let credentialSelector: String?

    var consoleTitle: String {
        name == harness.displayName ? name : "\(name) · \(harness.displayName)"
    }

    var providerDisplayName: String { Self.providerDisplayName(providerID) }

    /// The numbered name earlier versions gave an account added without one ("Claude Code account 6"),
    /// in each language the app has, so it is known whatever language the app shows now.
    private static let numberedNameFormats = L10n.translations(of: "%@ account %lld")

    /// Whether the account keeps a name Yardlet gave it rather than one the person chose: none, the
    /// harness's name, or an earlier version's numbered name. Rows name such an account by the address
    /// it signs in to (`AccountChoice.title`), and by its harness until that is known.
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
        guard let homePath else { return [:] }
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

/// Claude resumes a session ID from its config's `projects` folder. Two configs whose folders
/// resolve to one directory hold the same conversations, so a task can continue under either
/// login without moving or copying history. Session Switch account folders are configured this way.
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

/// Which accounts an existing task may continue under. The provider session ID never changes.
enum TaskAccountSwitch {
    static func supports(_ harness: HarnessKind) -> Bool { harness == .claudeCode }

    /// Claude changes the config folder only when both folders hold the same conversation history.
    static func allows(_ connection: ProviderConnection, for session: SessionRecord) -> Bool {
        guard connection.harness == session.harness else { return false }
        switch session.harness {
        case .claudeCode:
            return connection.homePath != nil && connection.credentialSelector == nil
                && ClaudeConversationStorage.isShared(session.connection, connection)
        default:
            return false
        }
    }
}

extension TaskAccountSwitch {
    /// Whether two accounts of `harness` keep their conversations in one place, so a task started
    /// under one could go on under the other: the same account, or Claude config folders whose
    /// `projects` resolve to one folder (`allows`).
    static func sharesConversations(_ first: ProviderConnection?, _ second: ProviderConnection?, harness: HarnessKind,
                                    environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if first?.id == second?.id { return true }
        return supports(harness) && ClaudeConversationStorage.isShared(first, second, environment: environment)
    }
}

/// A saved account whose tasks are moving to another of its folders before it leaves the list
/// (`AppModel.moveTasks(from:to:)`): how many still wait for their turn to end, or why some could not move.
struct AccountTaskMove: Equatable {
    let target: ProviderConnection
    var waiting = 0
    var failure: String?
    /// The target's own CLI reported its expected account.
    var isConfirmed = false
    var expectedAccount: String? = nil

    /// Confirmed and not failed: until the account leaves the list, new tasks start on the target
    /// instead (`ProviderConnectionStore.startConnection`), and a quit leaves the move to the next launch.
    var isUnderway: Bool { isConfirmed && failure == nil }
}

/// The tasks on a saved account, for confirming its removal: archived ones count too, and the working
/// ones are in a turn or waiting for an answer now.
struct AccountTaskCount: Equatable {
    var listed = 0
    var archived = 0
    var working = 0
    var total: Int { listed + archived }
}

enum ProviderConnectionError: LocalizedError {
    case invalidBinding, unreadableStore, signedOut, paymentRequired
    /// The harness (named) could not sign an account out, so nothing was deleted.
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

/// Reads a harness's default (native) login. Tests inject one; the app reads through the runtime.
typealias AccountSnapshotLoader = @Sendable (HarnessDescriptor, URL?) async -> HarnessAccountSnapshot
/// Reads a saved account. Tests inject one; the app reads through the runtime.
typealias ConnectionSnapshotLoader = @Sendable (ProviderConnection, URL?) async -> HarnessAccountSnapshot
/// Uses one reset of an account's plan limits (the account, the attempt's ID, the reset to take).
/// Tests inject one; the app calls the harness.
typealias UsageResetRunner = @MainActor (AccountChoice, String, String?) async throws -> AccountUsageResetOutcome

/// Where the person's use of a reset of an account's plan limits stands.
enum UsageResetState: Equatable {
    case using
    /// The harness answered; `left` is how many resets the account holds afterwards, when known.
    case answered(AccountUsageResetOutcome, left: Int?)
    /// The attempt got no answer. Using a reset again sends the same attempt, so at most one is used.
    case failed(String)
}

/// When a check request may reuse what is already known.
enum AccountCheckPolicy: Equatable, Sendable {
    /// Skip readings a check in this run confirmed less than `freshnessInterval` ago, and join a
    /// check already running. Lists use this when they appear.
    case ifStale
    /// Skip readings a check in this run confirmed less than this long ago, whoever asked for it, and
    /// join a check already running. A screen that reads again on a timer uses this (Home's usage band,
    /// every 15 minutes), so a reading another list or menu made meanwhile is used rather than read again.
    case ifOlderThan(TimeInterval)
    /// Check again even when the reading is fresh, but join a check already running: one started
    /// a moment ago answers the same question. The refresh button uses this.
    case refresh
    /// Start a new check and discard the answer of any check already running, because the account
    /// may have changed since it started (a sign-in ended, the runtime changed).
    case restart
}

/// A read of a default login that the caller runs itself (the sign-in console's probe). It
/// supersedes every check of that login started before it.
struct AccountReadToken: Equatable, Sendable {
    let key: String
    let generation: Int
}

/// The one owner of account readings: the saved accounts, the default (native) login of each
/// harness, how current each reading is, and the checks that replace them. Every account list and
/// the account chip read from here, and every check goes through `check(...)`, which runs one check
/// per account at a time and applies one freshness rule.
@MainActor @Observable
final class ProviderConnectionStore {
    private(set) var connections: [ProviderConnection] = []
    private(set) var snapshots: [String: HarnessAccountSnapshot] = [:] {
        didSet { onReadingsChange?() }
    }
    private(set) var defaultSnapshots: [HarnessKind: HarnessAccountSnapshot] = [:] {
        didSet { onReadingsChange?() }
    }
    private(set) var errorMessage: String?
    /// How current each shown reading is, keyed like `AccountChoice.id`.
    private(set) var readingStatus: [String: AccountReadingStatus] = [:]
    /// Accounts this store is checking now, keyed like `AccountChoice.id`.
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
    /// The account each choice last reported signed in, with its organization, from the remembered
    /// readings, so a choice names its account while it is being checked again and after it signed
    /// out or its sign-in expired, and signs in to it again. Display only: it binds nothing.
    var knownAccounts: [String: RememberedAccount] {
        if isRemoteStore { return remoteKnownAccounts }
        return cache.entries.compactMapValues(\.knownAccount)
    }
    /// The person's own answers to which accounts automatic assignment may use,
    /// by `AccountChoice.id`. An account without one follows `isInAutomaticAssignmentByDefault`.
    private(set) var automaticAssignment: [String: Bool] = [:]
    /// Settings › Harness Accounts: whether the person's new tasks start, by default, on the account
    /// automatic assignment picks (`startsNewTasksAutomatically`). On unless the person turned it off.
    private(set) var picksNewTaskAccount = true
    /// The harnesses whose new-task account the person chose themselves while Automatic was offered.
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
    @ObservationIgnored var onSelectionChange: (([HarnessKind: String]) -> Void)?
    /// A saved account left the list.
    @ObservationIgnored var onRemove: ((ProviderConnection) -> Void)?
    /// Every change to a reading, for the moves that follow which accounts have room
    /// (`AppModel.accountReadingsChanged`).
    @ObservationIgnored var onReadingsChange: (() -> Void)?
    /// Remote host hooks when this store backs a remote Settings view (§15.37).
    @ObservationIgnored var isRemoteStore = false
    @ObservationIgnored var onRemoteChoose: ((AccountChoice) -> Void)?
    @ObservationIgnored var onRemoteChooseAutomatic: ((HarnessKind) -> Void)?
    @ObservationIgnored var onRemoteSetPicksNewTaskAccount: ((Bool) -> Void)?
    @ObservationIgnored var onRemoteSetAutomaticAssignment: ((AccountChoice, Bool) -> Void)?
    @ObservationIgnored var onRemoteCheck: ((Set<HarnessKind>, AccountCheckPolicy) async -> Void)?
    /// The environment Codex's default login is read in, the one the app's Codex tasks run in.
    @ObservationIgnored var codexEnvironmentManager: CodexEnvironmentManager?
    /// Replace the runtime reads of default logins and saved accounts; nil reads the runtimes.
    @ObservationIgnored var defaultLoader: AccountSnapshotLoader?
    @ObservationIgnored var connectionLoader: ConnectionSnapshotLoader?
    @ObservationIgnored private let fileURL: URL?
    /// Where `automaticAssignment` and the accounts in `taskMoves` are kept; nil keeps them in memory.
    @ObservationIgnored private let defaults: UserDefaults?
    /// The environment default logins are found in (`CLAUDE_CONFIG_DIR`); tests give their own.
    @ObservationIgnored var defaultLoginEnvironment = ProcessInfo.processInfo.environment
    /// A login was just read signed in after being read as anything else, or for the first time
    /// (`isFirstReading`), which says nothing about the CLIs already running on it.
    @ObservationIgnored var onSignedIn: ((_ harness: HarnessKind, _ connection: ProviderConnection?,
                                          _ isFirstReading: Bool) -> Void)?
    /// Where Yardlet makes the folders of accounts added with a new sign-in; tests give their own.
    @ObservationIgnored var accountsRoot = CodexEnvironmentPaths.live().yardletRootURL.appending(path: "connections")
    /// The home folder discovery looks in; tests give their own.
    @ObservationIgnored var homeURL = FileManager.default.homeDirectoryForCurrentUser
    /// Moves a deleted account's folder to the Trash; tests remove it instead.
    @ObservationIgnored var moveToTrash: (URL) throws -> Void = { try Trash.move($0) }
    /// Folders with a Claude or Codex login or history that are not saved accounts, as last found.
    private(set) var discoveredHomes: [DiscoveredAccountHome] = []
    /// Saved accounts whose tasks are moving to another folder of the same account, by connection ID.
    /// One underway is kept between launches.
    private(set) var taskMoves: [String: AccountTaskMove] = [:]
    @ObservationIgnored private var readFailed = false
    @ObservationIgnored private var cache: AccountSnapshotCache
    /// The check running for each key; another request for the key waits for it.
    @ObservationIgnored private var runningChecks: [String: RunningCheck] = [:]
    /// Bumped by every check and outside read of a key; only the latest one's answer is shown.
    @ObservationIgnored private var generations: [String: Int] = [:]
    /// When a reading in this run last confirmed each key.
    @ObservationIgnored private var confirmedAt: [String: Date] = [:]
    @ObservationIgnored private var liveUpdateClients = 0
    @ObservationIgnored private var liveBroker: HarnessAccountBroker?
    @ObservationIgnored private var liveUpdates: Task<Void, Never>?
    /// Each account's use of a reset that the person has not dismissed, keyed like `AccountChoice.id`.
    private(set) var usageResetStates: [String: UsageResetState] = [:]
    /// The attempt each account's last use sent without getting an answer.
    @ObservationIgnored private var unansweredResetAttempts: [String: String] = [:]
    /// Replaces the harness call that uses a reset; nil calls the account's harness.
    @ObservationIgnored var usageResetRunner: UsageResetRunner?
    #if DEBUG
    var usesFixtureSnapshots = false
    #endif

    /// A reading confirmed this long ago is current enough to show without checking again.
    static let freshnessInterval: TimeInterval = 60

    private struct RunningCheck {
        let generation: Int
        let task: Task<Void, Never>
    }

    /// `snapshotCacheURL` remembers each account's last completed reading between launches, so
    /// the list shows it at once while the next check runs. Nil keeps readings in memory only.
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
                let saved = try JSONDecoder().decode([ProviderConnection].self, from: Data(contentsOf: fileURL))
                // A removed harness's accounts go with it. They are only Yardlet's routing records;
                // the logins stay in that harness's own store, and saved tasks keep their copy.
                connections = saved.filter { !HarnessCatalog.retired.contains($0.harness) }
                guard Set(connections.map(\.id)).count == connections.count else { throw ProviderConnectionError.invalidBinding }
                for connection in connections { try connection.validate(for: connection.harness) }
                if connections.count != saved.count { try? Self.write(connections, to: fileURL) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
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
    /// Kept only while the person has turned Automatic off for new tasks.
    static let picksNewTaskAccountKey = "Yardlet.automaticNewTaskAccount"
    /// `chosenNewTaskAccounts`, as harness IDs; kept only while one is chosen.
    static let chosenNewTaskAccountsKey = "Yardlet.chosenNewTaskAccounts"
    /// The accounts whose tasks are moving, each with the account they move to (connection IDs).
    static let taskMovesKey = "Yardlet.accountTaskMoves"

    static let snapshotCacheFileName = "account-snapshots.json"

    /// Shows each saved and default account's last completed reading until a check replaces it. An
    /// entry kept only for the account it named has no reading to show.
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

    /// Applies a check's answer to the reading shown under `key` and returns what to show.
    /// Signed in or out is shown and remembered; needing attention is shown and the remembered
    /// reading forgotten, all but the account it named. A check that could not finish keeps the
    /// last signed-in reading on screen, marked as not checked; a missing runtime is shown as it is.
    private func accept(_ snapshot: HarnessAccountSnapshot, key: String,
                        current: HarnessAccountSnapshot?, rechecksSubscription: Bool = false) -> HarnessAccountSnapshot {
        var snapshot = snapshot
        // Auth status can confirm the login while its subscription is still unusable.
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
            // A missing folder cannot establish that the subscription works again.
            if cache.entries[key]?.state != .paymentRequired { cache.remember(snapshot, key: key) }
            readingStatus[key] = .current
            shown = snapshot
        case .unavailable:
            readingStatus[key] = .current
            shown = snapshot
        }
        // A runtime found a moment later (the login shell's `PATH` is read after launch) is checked at once.
        confirmedAt[key] = readingStatus[key] == .current && snapshot.state != .unavailable ? Date() : nil
        return shown
    }

    /// Whether the row for `choice` is being checked by this store now.
    func isChecking(_ choice: AccountChoice) -> Bool { checkingKeys.contains(choice.id) }

    /// Whether a harness's default login is being checked now.
    func isCheckingDefault(_ harness: HarnessKind) -> Bool {
        checkingKeys.contains(AccountSnapshotCache.defaultKey(for: harness))
    }

    /// Whether a default login or saved account of any of these harnesses is being checked now.
    func isChecking(anyOf harnesses: some Sequence<HarnessKind>) -> Bool {
        let wanted = Set(harnesses)
        guard !wanted.isEmpty, !checkingKeys.isEmpty else { return false }
        let keys = Set(wanted.map(AccountSnapshotCache.defaultKey(for:)))
            .union(connections.filter { wanted.contains($0.harness) }.map(\.id))
        return !checkingKeys.isDisjoint(with: keys)
    }

    /// Whether `.ifStale` (or `.ifOlderThan(within)`) keeps the reading under `key` without checking again.
    func isFresh(_ key: String, now: Date = Date(), within: TimeInterval = freshnessInterval) -> Bool {
        guard (readingStatus[key] ?? .current) == .current, let confirmed = confirmedAt[key] else { return false }
        return now.timeIntervalSince(confirmed) < within
    }

    /// How current the reading shown for `choice` is; nil before any reading.
    func readingStatus(for choice: AccountChoice) -> AccountReadingStatus? { readingStatus[choice.id] }

    func connections(for harness: HarnessKind) -> [ProviderConnection] {
        connections.filter { $0.harness == harness }
    }

    /// How a message names a saved account: the name the person gave it, or its address and organization
    /// as its row shows them, with its folder when another saved account of the harness would read the same.
    func displayName(of connection: ProviderConnection) -> String {
        // A name that is the address itself (a folder found by its login) reads as the address does.
        func name(_ choice: AccountChoice) -> String {
            guard let connection = choice.connection, !connection.hasAutomaticName,
                  connection.name.caseInsensitiveCompare(choice.title) != .orderedSame else { return choice.fullTitle }
            return connection.name
        }
        let choices = choices(for: [connection.harness], includingMoving: true).filter { $0.connection != nil }
        guard let choice = choices.first(where: { $0.connection?.id == connection.id }) else {
            // An account no longer on the list (a task's, after its removal).
            return connection.hasAutomaticName ? connection.harness.displayName : connection.name
        }
        let shown = name(choice)
        guard choices.contains(where: { $0.id != choice.id && name($0) == shown }), let folder = choice.folderName
        else { return shown }
        return shown + " · " + L10n.format("Folder %@", folder)
    }

    func selected(for harness: HarnessKind) -> ProviderConnection? {
        guard let id = selection[harness] else { return nil }
        return connections.first { $0.id == id && $0.harness == harness }
    }

    // MARK: - Account folders

    /// The Claude config folder of the default login: the one other Claude folders share with.
    var claudeDefaultHome: URL {
        ClaudeSubagentTranscriptReader.configDirectory(connection: nil, environment: defaultLoginEnvironment, homeURL: homeURL)
    }

    var codexDefaultHome: URL {
        codexEnvironmentManager?.paths.nativeHomeURL
            ?? CodexEnvironmentPaths.live(environment: defaultLoginEnvironment, homeURL: homeURL).nativeHomeURL
    }

    /// Whether Yardlet made this account's folder for a new sign-in, so it may keep the folder's
    /// links current and remove the folder with the account.
    func isMadeByYardlet(_ connection: ProviderConnection) -> Bool {
        guard let path = connection.homePath else { return false }
        return PathRules.current.isStrictlyInside(Self.folder(URL(filePath: path)), folder: Self.folder(accountsRoot))
    }

    /// One spelling of a folder's path, to compare two spellings of one folder.
    private static func folder(_ url: URL) -> String { ProjectSidebarPresentation.normalizedPath(for: url) }

    /// Makes the folder for an account added with a new sign-in. A Claude folder shares everything
    /// but its login with the default folder (`ClaudeAccountHome`), as Session Switch's do.
    func makeAccountHome(for harness: HarnessKind) throws -> URL {
        let home = accountsRoot.appending(path: UUID().uuidString).appending(path: harness.rawValue)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        if harness == .claudeCode { try ClaudeAccountHome.prepareNewHome(home, primary: claudeDefaultHome) }
        return home
    }

    /// What sharing a Claude account's folder with the default folder would change; nil for other
    /// accounts.
    func sharingPlan(for connection: ProviderConnection) -> ClaudeAccountHome.Plan? {
        guard connection.harness == .claudeCode, let path = connection.homePath else { return nil }
        return ClaudeAccountHome.plan(home: URL(filePath: path), primary: claudeDefaultHome)
    }

    /// Makes the links the person approved in a sharing plan.
    func share(_ connection: ProviderConnection, plan: ClaudeAccountHome.Plan) throws {
        guard connection.harness == .claudeCode, let path = connection.homePath else { return }
        try ClaudeAccountHome.apply(plan, home: URL(filePath: path), primary: claudeDefaultHome)
    }

    /// Looks again for folders with a login or history that are not saved accounts.
    func findUnsavedAccountHomes() async {
        #if DEBUG
        guard !usesFixtureSnapshots else { return }
        #endif
        let saved = connections
        let defaults: [HarnessKind: URL] = [.claudeCode: claudeDefaultHome, .codex: codexDefaultHome]
        let environment = defaultLoginEnvironment
        let home = homeURL
        let found = await Task.detached(priority: .utility) {
            AccountHomeDiscovery.find(saved: saved, defaults: defaults, environment: environment, homeURL: home)
        }.value
        // An account saved meanwhile is no longer one to add.
        let savedPaths = Set(connections.compactMap { $0.homePath.map { Self.folder(URL(filePath: $0)) } })
        discoveredHomes = found.filter { !savedPaths.contains($0.path) }
    }

    /// The accounts a conversation can be imported under: those that can be chosen, then the found
    /// folders of the harness, named as found (importing under one saves it, `saveIfFound`).
    func importChoices(for harness: HarnessKind) -> [AccountChoice] {
        choices(for: [harness]).filter(\.canSelect) + discoveredHomes.filter { $0.harness == harness }.map {
            AccountChoice(harness: harness, connection: $0.connection, snapshot: nil,
                          knownLabel: L10n.format("%@ (folder found)", $0.title))
        }
    }

    /// Saves the found folder a conversation is being imported under, so the task's account is one
    /// the account lists show. Any other connection is left as it is.
    func saveIfFound(_ connection: ProviderConnection?) throws {
        guard let connection, let found = discoveredHomes.first(where: { $0.connection.id == connection.id }) else { return }
        try add(found)
    }

    /// Saves a found folder as an account, as it is.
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
        // A folder saved by any route is no longer one to add.
        if let path = connection.homePath.map({ Self.folder(URL(filePath: $0)) }) {
            discoveredHomes.removeAll { $0.harness == connection.harness && $0.path == path }
        }
    }

    // MARK: - Removing

    /// The command that signs a harness's own login out of an account folder without asking.
    private static let signOutArguments: [HarnessKind: [String]] = [
        .claudeCode: ["auth", "logout"], .codex: ["logout"], .grokBuild: ["logout"]
    ]

    /// Takes a saved account off Yardlet's list: its record, its remembered reading, the new-task
    /// choice and its automatic-assignment answer. The login and its folder stay, and tasks keep
    /// their own copy of the binding, so they go on in that folder under the same storage scope.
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
        // A move to this account is over too; the account it came from takes new tasks again.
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

    // MARK: - Moving an account's tasks

    /// Signed-in accounts sharing the same projects directory, with duplicate logins first.
    func taskMoveTargets(for connection: ProviderConnection) -> [ProviderConnection] {
        let source = accountKey(for: connection)
        var duplicates: [ProviderConnection] = []
        var others: [ProviderConnection] = []
        for target in connections where canMoveTasks(from: connection, to: target) {
            guard let key = accountKey(for: target) else { continue }
            if key == source { duplicates.append(target) } else { others.append(target) }
        }
        return duplicates + others
    }

    func canMoveTasks(from source: ProviderConnection, to target: ProviderConnection) -> Bool {
        TaskAccountSwitch.supports(source.harness) && source.id != target.id && source.harness == target.harness
            && duplicateOwners[target.id] == nil && taskMoves[target.id] == nil && snapshots[target.id]?.state == .signedIn
            && ClaudeConversationStorage.isShared(source, target)
    }

    func accountKey(for connection: ProviderConnection) -> String? {
        if let key = AccountIdentityProjection.accountKey(snapshot: snapshots[connection.id]) { return key }
        let last = cache.entries[connection.id]?.knownAccount
        return AccountIdentityProjection.accountKey(label: last?.label, organization: last?.organization)
    }

    /// Whether a login a Claude CLI reported just now is the account `connection` was last read as.
    func isSameAccount(_ reported: HarnessAccountBroker.ClaudeAccountIdentity?, as connection: ProviderConnection) -> Bool {
        guard let reported, let account = AccountIdentityProjection.accountKey(snapshot: snapshots[connection.id]) else {
            return false
        }
        return AccountIdentityProjection.accountKey(label: reported.displayLabel,
                                                    organization: reported.groupingOrganization) == account
    }

    /// Moves an account's tasks to `target` once its CLI confirmed the destination account. From now on new
    /// tasks start there instead: the account is no choice for one (`choices(for:)`), and the new-task
    /// choice moves to `target`.
    func beginTaskMove(from source: ProviderConnection, to target: ProviderConnection, expectedAccount: String) {
        noteTaskMove(AccountTaskMove(target: target, isConfirmed: true, expectedAccount: expectedAccount), for: source.id)
        if selection[source.harness] == source.id { selection[source.harness] = target.id }
    }

    /// Shows how moving an account's tasks goes on its row, until it leaves the list.
    func noteTaskMove(_ move: AccountTaskMove, for connectionID: String) {
        guard taskMoves[connectionID] != move, connections.contains(where: { $0.id == connectionID }) else { return }
        let underway = movesUnderway
        taskMoves[connectionID] = move
        if movesUnderway != underway {
            recentRegistrations[move.target.harness] = nil
            saveTaskMoves()
        }
    }

    /// Whether new tasks start elsewhere because the account's tasks are moving away.
    func isMovingAway(_ connection: ProviderConnection) -> Bool { taskMoves[connection.id]?.isUnderway == true }

    /// The account a new task chosen to start on `connection` starts on: the folder its tasks are
    /// moving to, which keeps the same conversations.
    func startConnection(_ connection: ProviderConnection?) -> ProviderConnection? {
        guard let connection else { return nil }
        let move = taskMoves[connection.id]
        let target = move.flatMap { $0.isUnderway ? $0.target : nil } ?? connection
        guard let owner = duplicateOwners[target.id] else { return target }
        return connections.first { $0.id == owner && $0.harness == target.harness }
    }

    /// Each move underway: its account and target, by connection ID.
    private var movesUnderway: [String: [String: String]] {
        taskMoves.filter(\.value.isUnderway).mapValues { ["target": $0.target.id, "account": $0.expectedAccount].compactMapValues { $0 } }
    }

    /// Keeps the moves underway, so one a quit cut off goes on at the next launch
    /// (`AppModel.continueAccountTaskMoves`). Nothing is kept once none is.
    private func saveTaskMoves() {
        guard !readFailed else { return }
        let underway = movesUnderway
        if underway.isEmpty { defaults?.removeObject(forKey: Self.taskMovesKey) }
        else { defaults?.set(underway, forKey: Self.taskMovesKey) }
    }

    /// The moves the last launch left underway. One whose account or target left the list meanwhile
    /// is over.
    private func restoreTaskMoves() {
        guard !readFailed, let saved = defaults?.dictionary(forKey: Self.taskMovesKey) else { return }
        for (id, value) in saved {
            let move = value as? [String: String]
            guard let source = connections.first(where: { $0.id == id }),
                  let targetID = move?["target"] ?? value as? String,
                  let target = connections.first(where: { $0.id == targetID }) else { continue }
            // Older versions could only move between folders of the source's own account.
            let expected = move?["account"] ?? accountKey(for: source)
            taskMoves[id] = AccountTaskMove(target: target, isConfirmed: true, expectedAccount: expected)
        }
        if taskMoves.count != saved.count { saveTaskMoves() }
    }

    /// Whether deleting the account's folder leaves its conversations where they are: a Claude
    /// folder whose `projects` is the default login's.
    func keepsConversationsInDefaultFolder(_ connection: ProviderConnection) -> Bool {
        connection.harness == .claudeCode
            && ClaudeConversationStorage.isShared(connection, nil, environment: defaultLoginEnvironment)
    }

    /// Whether the account's folder is one Yardlet made for a sign-in and can sign out and delete:
    /// `<accountsRoot>/<UUID>/<harness>` of a harness whose CLI signs out without asking.
    func canSignOutAndDelete(_ connection: ProviderConnection) -> Bool {
        guard duplicateOwners[connection.id] == nil, !duplicateOwners.values.contains(connection.id),
              !heldAccountReads.contains(connection.id), Self.signOutArguments[connection.harness] != nil, isMadeByYardlet(connection),
              let path = connection.homePath else { return false }
        let relative = PathRules.current.relativePath(of: Self.folder(URL(filePath: path)), in: Self.folder(accountsRoot))
        return relative?.split(separator: "/").count == 2
    }

    /// Signs a Yardlet-made account out with its own CLI, then takes it off the list, removes the
    /// links in its folder (so nothing the folder shares can be reached) and moves the folder to
    /// the Trash. When the CLI cannot sign out, nothing changes.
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
        try moveToTrash(home.deletingLastPathComponent())
    }

    private static func write(_ connections: [ProviderConnection], to fileURL: URL) throws {
        try StateFile.write(JSONEncoder().encode(connections), to: fileURL, isPrivate: true)
    }

    /// Shows a saved account's reading that was read outside `check(...)`; a check of that account
    /// still running no longer changes it.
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

    /// A Claude turn can report billing even before the first account lookup finishes.
    func recordSubscriptionPayment(required: Bool, for connection: ProviderConnection?) {
        if let connection, !connections.contains(where: { $0.id == connection.id }) { return }
        let key = connection?.id ?? AccountChoice.nativeID(for: .claudeCode)
        let current = snapshot(for: .claudeCode, connection: connection)
        // A second refusal also invalidates an explicit recheck that is still in flight.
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

    /// A Claude session's own plan-limit report, applied to the account it runs under so the
    /// account list follows it without another check. An account never checked stays unchecked.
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

    // MARK: - Automatic assignment

    /// Whether Yardlet may start an agent's task on this account by itself. Never for a harness that
    /// rules it out (`HarnessConnectionCapabilities.allowsAutomaticAssignment`), whatever is stored.
    func isInAutomaticAssignment(_ choice: AccountChoice) -> Bool {
        guard duplicateOwners[choice.id] == nil, !heldAccountReads.contains(choice.id), Self.allowsAutomaticAssignment(choice.harness) else { return false }
        return automaticAssignment[choice.id] ?? isInAutomaticAssignmentByDefault(choice)
    }

    static func allowsAutomaticAssignment(_ harness: HarnessKind) -> Bool {
        HarnessConnectionCapabilities.capabilities(for: harness).allowsAutomaticAssignment
    }

    /// Unless the person said otherwise, automatic assignment uses the harness's default login and
    /// the accounts that keep their conversations with it (`TaskAccountSwitch.sharesConversations`):
    /// a task started there is in the same history as the person's own, and can move to another of
    /// them at a limit. Session Switch's Claude folders share `~/.claude/projects`; a Codex login in
    /// another `CODEX_HOME` keeps its own history, so it stays out until the person includes it.
    func isInAutomaticAssignmentByDefault(_ choice: AccountChoice) -> Bool {
        sharesConversationsWithDefaultLogin(choice)
    }

    /// Whether an account keeps its conversations where the harness's default login does.
    func sharesConversationsWithDefaultLogin(_ choice: AccountChoice) -> Bool {
        if isRemoteStore { return automaticAssignment[choice.id] ?? (choice.connection == nil) }
        return TaskAccountSwitch.sharesConversations(choice.connection, nil, harness: choice.harness,
                                                     environment: defaultLoginEnvironment)
    }

    /// The person includes an account in automatic assignment or leaves it out. An answer the same as
    /// the default is forgotten, so the default applies again.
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

    /// Forgets the answers kept for accounts of a harness automatic assignment never uses, so none lingers.
    private func forgetBarredAssignmentAnswers() {
        let barred = Set(HarnessCatalog.builtIns.map(\.id).filter { !Self.allowsAutomaticAssignment($0) }
            .map(AccountChoice.nativeID(for:)))
            .union(connections.filter { !Self.allowsAutomaticAssignment($0.harness) }.map(\.id))
        guard automaticAssignment.keys.contains(where: barred.contains) else { return }
        automaticAssignment = automaticAssignment.filter { !barred.contains($0.key) }
        saveAutomaticAssignment()
    }

    // MARK: - Automatic account for new tasks

    /// Whether the new-task account menu offers Automatic for `harness`: the setting is on and more
    /// than one account a task can start on is in automatic assignment.
    func offersAutomaticNewTaskAccount(for harness: HarnessKind) -> Bool {
        picksNewTaskAccount
            && choices(for: [harness]).filter { $0.canSelect && isInAutomaticAssignment($0) }.count > 1
    }

    /// Whether the person's next task on `harness` starts on the account automatic assignment picks when
    /// it is sent (`AppModel.newTaskAccount`): Automatic is offered and the person has not chosen an account.
    func startsNewTasksAutomatically(for harness: HarnessKind) -> Bool {
        offersAutomaticNewTaskAccount(for: harness) && !chosenNewTaskAccounts.contains(harness)
    }

    /// Automatic, chosen from the new-task account menu.
    func chooseAutomaticNewTaskAccount(for harness: HarnessKind) {
        if let onRemoteChooseAutomatic {
            onRemoteChooseAutomatic(harness)
            return
        }
        setChosenNewTaskAccount(false, for: harness)
    }

    /// Turns Automatic for new tasks on or off. Off forgets the accounts chosen instead of it, so only
    /// the setting itself is kept, and the menu is as it was without Automatic.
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

    /// The smallest share any of an account's plan limits has left, from its last reading.
    func remainingFraction(for connection: ProviderConnection) -> Double? {
        snapshots[connection.id].flatMap(Self.remainingFraction)
    }

    nonisolated static func remainingFraction(_ snapshot: HarnessAccountSnapshot) -> Double? {
        snapshot.usage.filter { $0.evidence == .exactQuota }
            .compactMap { $0.usedFraction.map { max(0, 1 - $0) } }.min()
    }

    /// Shows default logins' readings that were read outside `check(...)` (the Codex account
    /// monitor, a fixture); a check of that login still running no longer changes it.
    func publishDefaults(_ values: [HarnessAccountSnapshot]) {
        for value in values { finishRead(beginRead(ofDefault: value.harness), with: value) }
    }

    /// Starts a read of a harness's default login that the caller runs itself. Checks of the login
    /// that started earlier no longer change what is shown.
    func beginRead(ofDefault harness: HarnessKind) -> AccountReadToken {
        let key = AccountSnapshotCache.defaultKey(for: harness)
        return AccountReadToken(key: key, generation: supersede(key))
    }

    /// Whether no check or read of the same login started after this one.
    func isLatest(_ token: AccountReadToken) -> Bool { generations[token.key] == token.generation }

    /// Shows the answer of a read begun with `beginRead(ofDefault:)` unless a later check or read
    /// of the login has started since. Returns whether it was shown.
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

    /// A login read signed in after it was read as anything else, or never read before (a sign-in
    /// that finished ahead of the first check): the tasks that failed without it can go on.
    private func announceSignIn(of connection: ProviderConnection?, harness: HarnessKind,
                                before: AccountAuthState?, reading: HarnessAccountSnapshot?) {
        guard reading?.state == .signedIn || reading?.state == .paymentRequired else { return }
        // The sign-in is the next task's at once, not after the next check of the list.
        replaceSignedOutDefaultSelection(for: harness)
        guard reading?.state == .signedIn, before != .signedIn, before != .paymentRequired else { return }
        onSignedIn?(harness, connection, before == nil)
    }

    /// Ends the check running for `key` as far as the shown reading goes, and returns the
    /// generation the next reading of it carries.
    @discardableResult
    private func supersede(_ key: String) -> Int {
        let generation = (generations[key] ?? 0) + 1
        generations[key] = generation
        if runningChecks.removeValue(forKey: key) != nil {
            checkingKeys.remove(key)
        }
        return generation
    }

    /// The accounts of `harnesses` a task can start on, in the list's order. An account whose tasks
    /// are moving away (`isMovingAway`) is none; `includingMoving` keeps it for the lists that show it.
    func choices(for harnesses: [HarnessKind], includingMoving: Bool = false) -> [AccountChoice] {
        AccountChoiceProjection.choices(harnesses: harnesses,
            connections: includingMoving ? connections : connections.filter { !isMovingAway($0) && duplicateOwners[$0.id] == nil },
            defaults: defaultSnapshots, snapshots: snapshots, knownAccounts: knownAccounts).map(markRegistration)
    }

    /// The account a conversation from another app comes in under unless the person picks
    /// another: the one this harness's new tasks start on, else the first that can be chosen.
    /// The import sheet starts on it, and following the other apps' lists uses it.
    func defaultImportChoice(for harness: HarnessKind) -> AccountChoice? {
        let accounts = choices(for: [harness]).filter(\.canSelect)
        return accounts.first { $0.connection?.id == selection[harness] } ?? accounts.first
    }

    /// The account the person's new tasks on the choice's harness start on. Chosen while Automatic is
    /// offered, it stands instead of Automatic until the person chooses Automatic again.
    func choose(_ choice: AccountChoice) {
        guard duplicateOwners[choice.id] == nil, choice.canSelect, !(choice.connection.map(isMovingAway) ?? false) else { return }
        if let onRemoteChoose {
            onRemoteChoose(choice)
            return
        }
        if offersAutomaticNewTaskAccount(for: choice.harness) { setChosenNewTaskAccount(true, for: choice.harness) }
        selection[choice.harness] = choice.connection?.id
    }

    // Swift 6.4.1's optimizer on Windows stops on this function in a release build (SimplifyCFG: "Erasing block
    // argument that has uses"); it runs only when a host's accounts arrive, so it is left unoptimized.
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
            // The account the host remembers for a login that names none now; an older host's
            // unchecked row names it by its name.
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

    /// Checks the accounts a new task can start on with `harness`, as the new-task screen's
    /// account control and a suggestion's Options list them: the default login, and the saved
    /// accounts too when a signed-out default is hidden next to them, so one can be chosen, or when
    /// the next task starts on the one automatic assignment picks.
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

    // MARK: - Checks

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

    /// The one way account readings are checked. Checks the default login of each harness in
    /// `defaultsOf` and the saved accounts of each harness in `savedOf` (nil means every harness;
    /// `connectionIDs` narrows the saved accounts) side by side, and returns when all have
    /// answered. Each row updates as soon as its own answer arrives. A request for an account whose
    /// check is already running waits for that check instead of starting another process.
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
                self.applyDefault(snapshot, rechecksSubscription: retry && snapshot.usageProbeFailed != true)
            }
            if let task { running.append(task) }
        }
        // Each saved account is checked by its own CLI process, so they run side by side.
        for connection in saved where connections.contains(connection) && duplicateOwners[connection.id] == nil {
            let retry = rechecksSubscription && needsSubscriptionRecheck(for: connection.harness, connection: connection)
            let task = schedule(connection.id, policy: retry ? .restart : policy) { isLatest in
                guard isLatest(), self.duplicateOwners[connection.id] == nil else { return }
                let value = await self.read(connection, executableURL: runtimeSelections.selectedURL(for: connection.harness),
                                            statusOnly: self.heldAccountReads.contains(connection.id))
                guard isLatest(), self.connections.contains(connection) else { return }
                self.apply(value, for: connection, rechecksSubscription: retry && value.usageProbeFailed != true)
            }
            if let task { running.append(task) }
        }
        for task in running { await task.value }
        replaceSignedOutDefaultSelection(for: harness)
    }

    /// Starts `work` as the check for `key`, or returns the check already running for it; nil when
    /// the policy keeps a fresh reading. The row under `key` shows a spinner meanwhile.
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

    /// Reads a harness's default login, or the login a sign-in console works with (`connection`).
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

    /// Publish the login the CLI actually stored before the console returns to the account list.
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
        // A folder Yardlet made in the shared shape links what the default folder gained since, as
        // Session Switch prepares its folders before each launch. Only missing links and empty
        // folders change. A folder made before keeps its own history and changes only when the
        // person shares it.
        if connection.harness == .claudeCode, isMadeByYardlet(connection), let plan = sharingPlan(for: connection),
           plan.hasChanges, plan.sharesConversations {
            try? share(connection, plan: plan)
        }
        return await ProviderConnectionService.snapshot(connection, executableURL: executableURL, statusOnly: statusOnly)
    }

    // MARK: - Live Codex updates

    /// Follows Codex's own account notifications while an accounts page is open, so a sign-in or
    /// a limit change shows without another check. Each call needs a matching `stopLiveUpdates()`.
    /// The monitor owns one App Server process and never starts a thread or a turn.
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
            // The checks still answer when an older runtime cannot keep a notification stream open.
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

    // MARK: - Usage resets

    func snapshot(for harness: HarnessKind, connection: ProviderConnection?) -> HarnessAccountSnapshot? {
        connection.map { snapshots[$0.id] } ?? defaultSnapshots[harness]
    }

    /// A missing folder or runtime can temporarily hide the billing refusal from the displayed reading.
    func needsSubscriptionRecheck(for harness: HarnessKind, connection: ProviderConnection?) -> Bool {
        let key = connection?.id ?? AccountSnapshotCache.defaultKey(for: harness)
        return snapshot(for: harness, connection: connection)?.state == .paymentRequired || cache.entries[key]?.state == .paymentRequired
    }

    /// The account a task runs under, as its row in an account list shows it.
    func choice(for harness: HarnessKind, connection: ProviderConnection?) -> AccountChoice {
        let saved = connection.map { connection in connections.first { $0.id == connection.id } ?? connection }
        return markRegistration(AccountChoice(harness: harness, connection: saved,
            snapshot: snapshot(for: harness, connection: saved),
            known: knownAccounts[saved?.id ?? AccountChoice.nativeID(for: harness)]))
    }

    /// Checks the one account `choice` names.
    func check(_ choice: AccountChoice, policy: AccountCheckPolicy = .ifStale, rechecksSubscription: Bool = false,
               runtimeSelections: RuntimeSelectionStore) async {
        await check(defaultsOf: choice.connection == nil ? [choice.harness] : [],
            savedOf: choice.connection == nil ? [] : [choice.harness],
            connectionIDs: Set(choice.connection.map { [$0.id] } ?? []), policy: policy,
            rechecksSubscription: rechecksSubscription, runtimeSelections: runtimeSelections)
    }

    /// The person uses one reset of `choice`'s plan limits, after confirming it: the harness's own
    /// call under that account's login takes the reset that expires first, then the account is
    /// checked again so its limits and count show what changed. An attempt that got no answer is
    /// sent again as it was, so a reset is never used twice for one press.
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

    /// Forgets an answered or failed use once the person has seen it. An unanswered attempt is still
    /// sent again by the next use.
    func dismissUsageReset(for choice: AccountChoice) {
        guard let state = usageResetStates[choice.id], state != .using else { return }
        usageResetStates[choice.id] = nil
    }

    func usageSummary(for connection: ProviderConnection) -> String {
        guard let snapshot = snapshots[connection.id] else { return L10n.string("Not checked") }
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

    /// New tasks must not start on a default login the runtime reports as signed out while a saved
    /// account is signed in, nor on a Claude default login whose status could not be confirmed:
    /// `claude auth status` covers every way the CLI can sign in, so a default login it cannot vouch
    /// for is no account to prefer over one it can. The saved account with the most limit left
    /// becomes the choice. A Claude subscription refusal also replaces a saved selection that cannot run.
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
        // Only a sign-in a check confirmed in this run counts; a remembered one may have ended since.
        for connection in connections(for: harness) where snapshots[connection.id]?.state == .signedIn
            && readingStatus[connection.id] == .current && duplicateOwners[connection.id] == nil && !isMovingAway(connection) {
            let left = snapshots[connection.id]?.usage.filter { $0.evidence == .exactQuota }
                .compactMap { $0.usedFraction.map { 1 - $0 } }.min() ?? 1
            if best == nil || left > best!.left { best = (connection, left) }
        }
        if let best { selection[harness] = best.connection.id }
    }
}
