import Foundation
import Observation
import YardletAgentTools
import YardletRemote

protocol OAuthUserAgent: Sendable {
    func startLoopback(port: UInt16?, state: String) async throws -> any OAuthLoopbackReceiving
    func open(_ url: URL) async -> Bool
    func confirm(_ confirmation: ConnectorSignInConfirmation) async -> Bool
}

enum ConnectorSignInContext {
    @TaskLocal static var userAgent: (any OAuthUserAgent)?
    @TaskLocal static var onCancel: (@MainActor @Sendable () -> Void)?
    @TaskLocal static var onAccountSettled: (@MainActor @Sendable (UUID) -> Void)?
}

protocol OAuthLoopbackReceiving: Sendable {
    var redirectURI: URL { get }
    func callback() async throws -> URL
    func stop()
}

typealias ConnectorTaskChoices = [UUID: Set<UUID>]

struct ConnectorSavedSettings {
    var connectors: [ConnectorRecord] = []
    var taskChoices: ConnectorTaskChoices = [:]
    var googleAppClientID: String?
    var googleMigrations: [UUID: Result<GoogleAccountCredentials.Migration, Error>]?
    var microsoftApp: MicrosoftOAuth.App?
    var canRead = true
}

@MainActor
protocol ConnectorRepository {
    func canRead() -> Bool
    func load() -> [ConnectorRecord]
    func save(_ records: [ConnectorRecord])
    func loadTaskChoices() -> ConnectorTaskChoices
    func saveTaskChoices(_ choices: ConnectorTaskChoices)
    func loadGoogleAppClientID() -> String?
    func saveGoogleAppClientID(_ clientID: String?)
    func loadMicrosoftApp() -> MicrosoftOAuth.App?
    func saveMicrosoftApp(_ app: MicrosoftOAuth.App?)
    func loadSettings() -> ConnectorSavedSettings
    var onKept: (@MainActor (Bool) -> Void)? { get set }
    func finishSaving()
    func waitUntilReadable() async
}

extension ConnectorRepository {
    func loadSettings() -> ConnectorSavedSettings {
        ConnectorSavedSettings(connectors: load(), taskChoices: loadTaskChoices(),
                               googleAppClientID: loadGoogleAppClientID(), microsoftApp: loadMicrosoftApp(),
                               canRead: canRead())
    }

    func finishSaving() {}
    func waitUntilReadable() async {}
}

@MainActor
final class InMemoryConnectorRepository: ConnectorRepository {
    var records: [ConnectorRecord]
    var taskChoices: ConnectorTaskChoices
    var googleAppClientID: String?
    var microsoftApp: MicrosoftOAuth.App?
    var onKept: (@MainActor (Bool) -> Void)?

    init(records: [ConnectorRecord] = [], taskChoices: ConnectorTaskChoices = [:], googleAppClientID: String? = nil,
         microsoftApp: MicrosoftOAuth.App? = nil) {
        self.records = records
        self.taskChoices = taskChoices
        self.googleAppClientID = googleAppClientID
        self.microsoftApp = microsoftApp
    }

    func canRead() -> Bool { true }
    func load() -> [ConnectorRecord] { records }
    func save(_ records: [ConnectorRecord]) { self.records = records }
    func loadTaskChoices() -> ConnectorTaskChoices { taskChoices }
    func saveTaskChoices(_ choices: ConnectorTaskChoices) { taskChoices = choices }
    func loadGoogleAppClientID() -> String? { googleAppClientID }
    func saveGoogleAppClientID(_ clientID: String?) { googleAppClientID = clientID }
    func loadMicrosoftApp() -> MicrosoftOAuth.App? { microsoftApp }
    func saveMicrosoftApp(_ app: MicrosoftOAuth.App?) { microsoftApp = app }
}

struct FileConnectorRepository: ConnectorRepository {
    private struct Snapshot: Codable {
        var version = 1
        var connectors: [ConnectorRecord]
        var offInTasks: [String: [String]]?
        var googleOAuthClientID: String?
        var microsoftOAuthApp: MicrosoftOAuth.App?
    }

    let fileURL: URL
    private let writer: Writer

    nonisolated init(fileURL: URL, retryDelay: TimeInterval? = StateFileWriter.usualRetryDelay) {
        self.fileURL = fileURL
        writer = Writer(fileURL: fileURL, retryDelay: retryDelay)
    }

    static func live(homeURL: URL = FileManager.default.homeDirectoryForCurrentUser) -> FileConnectorRepository {
        FileConnectorRepository(fileURL: homeURL
            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
            .appending(path: "connectors.json"))
    }

    nonisolated private func snapshot() throws -> Snapshot? {
        try Self.contents(of: fileURL).map { try JSONDecoder.connectors.decode(Snapshot.self, from: $0) }
    }

    nonisolated private static func contents(of fileURL: URL) throws -> Data? {
        try StateFile.data(fileURL)
    }

    func canRead() -> Bool {
        do { _ = try snapshot(); return true } catch { return false }
    }

    func load() -> [ConnectorRecord] {
        (try? snapshot())?.connectors ?? []
    }

    func save(_ records: [ConnectorRecord]) {
        writer.update { $0.connectors = records }
    }

    func loadTaskChoices() -> ConnectorTaskChoices {
        Self.taskChoices((try? snapshot())?.offInTasks)
    }

    nonisolated func loadSettings() -> ConnectorSavedSettings {
        do {
            let snapshot = try snapshot()
            return ConnectorSavedSettings(connectors: snapshot?.connectors ?? [],
                                          taskChoices: Self.taskChoices(snapshot?.offInTasks),
                                          googleAppClientID: snapshot?.googleOAuthClientID,
                                          microsoftApp: snapshot?.microsoftOAuthApp)
        } catch {
            return ConnectorSavedSettings(canRead: false)
        }
    }

    nonisolated private static func taskChoices(_ offInTasks: [String: [String]]?) -> ConnectorTaskChoices {
        var choices: ConnectorTaskChoices = [:]
        for (task, connectors) in offInTasks ?? [:] {
            guard let taskID = UUID(uuidString: task) else { continue }
            let ids = Set(connectors.compactMap(UUID.init(uuidString:)))
            if !ids.isEmpty { choices[taskID] = ids }
        }
        return choices
    }

    func saveTaskChoices(_ choices: ConnectorTaskChoices) {
        writer.update {
            let kept = choices.filter { !$0.value.isEmpty }
            $0.offInTasks = kept.isEmpty ? nil : Dictionary(uniqueKeysWithValues: kept.map { task, connectors in
                (task.uuidString, connectors.map(\.uuidString).sorted())
            })
        }
    }

    func loadGoogleAppClientID() -> String? {
        (try? snapshot())?.googleOAuthClientID
    }

    func saveGoogleAppClientID(_ clientID: String?) {
        writer.update { $0.googleOAuthClientID = clientID }
    }

    func loadMicrosoftApp() -> MicrosoftOAuth.App? {
        (try? snapshot())?.microsoftOAuthApp
    }

    func saveMicrosoftApp(_ app: MicrosoftOAuth.App?) {
        writer.update { $0.microsoftOAuthApp = app }
    }

    var onKept: (@MainActor (Bool) -> Void)? {
        get { writer.onKept }
        nonmutating set { writer.onKept = newValue }
    }

    func finishSaving() {
        writer.finish()
    }

    func waitUntilReadable() async { await StateFile.waitUntilReadable(fileURL) }

    private final class Writer: @unchecked Sendable {
        typealias Change = @Sendable (inout Snapshot) -> Void

        private let fileURL: URL
        private let queue = DispatchQueue(label: "yardlet.connectors.file", qos: .utility)
        private let lock = NSLock()
        private let retryDelay: TimeInterval?
        private var changes: [Change] = []
        private var willWrite = false
        private var failures = 0
        private var willRetry = false
        private var hook: (@MainActor (Bool) -> Void)?
        private var known: (data: Data, snapshot: Snapshot)?
        private let encoder: JSONEncoder = {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            return encoder
        }()

        init(fileURL: URL, retryDelay: TimeInterval?) {
            self.fileURL = fileURL
            self.retryDelay = retryDelay
        }

        var onKept: (@MainActor (Bool) -> Void)? {
            get { lock.withLock { hook } }
            set { lock.withLock { hook = newValue } }
        }

        func update(_ change: @escaping Change) {
            let starts = lock.withLock {
                changes.append(change)
                defer { willWrite = true }
                return !willWrite
            }
            if starts { queue.async { self.write() } }
        }

        func finish() {
            queue.sync { write() }
        }

        private enum Outcome { case written, unwritten, unread, damaged }

        private func write() {
            let (waiting, report) = lock.withLock {
                willWrite = false
                return (changes, hook)
            }
            guard !waiting.isEmpty else { return }
            let outcome = write(waiting)
            if outcome == .written || outcome == .damaged {
                lock.withLock { changes.removeFirst(waiting.count) }
                failures = 0
            } else {
                writeLater()
            }
            let isRead = outcome == .written || outcome == .unwritten
            if let report { Task { @MainActor in report(isRead) } }
        }

        private func writeLater() {
            guard let retryDelay, !willRetry else { return }
            willRetry = true
            let delay = min(retryDelay * pow(2, Double(failures)), StateFileWriter.longestRetryDelay)
            failures += 1
            queue.asyncAfter(deadline: .now() + delay) {
                self.willRetry = false
                self.write()
            }
        }

        private func write(_ changes: [Change]) -> Outcome {
            let data: Data?
            var next: Snapshot
            do { data = try FileConnectorRepository.contents(of: fileURL) } catch { return .unread }
            do {
                next = if let data, let known, known.data == data {
                    known.snapshot
                } else if let data {
                    try JSONDecoder.connectors.decode(Snapshot.self, from: data)
                } else {
                    Snapshot(connectors: [])
                }
            } catch {
                return .damaged
            }
            for change in changes { change(&next) }
            guard let encoded = try? encoder.encode(next) else { return .written }
            var saved = true
            if encoded != data { saved = (try? StateFile.write(encoded, to: fileURL, isPrivate: true)) != nil }
            StateFile.report(fileURL, saved: saved)
            if saved { known = (encoded, next) }
            return saved ? .written : .unwritten
        }
    }
}

private extension JSONDecoder {
    static var connectors: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

@MainActor
@Observable
final class ConnectorCenter: ConnectorToolProviding {
    struct Environment {
        var repository: any ConnectorRepository
        var credentials: any ConnectorCredentialStoring
        var http: any ConnectorHTTPTransport
        var userAgent: (any OAuthUserAgent)?
        var sha256: @Sendable (Data) -> Data
        var clientVersion: String
        var now: @Sendable () -> Date = { Date() }
        var signInTimeout: Duration = .seconds(300)
        var toolListMaximumAge: TimeInterval = 12 * 60 * 60
        var nativeHomes: @MainActor () -> [NativeMCPHome] = { [] }
        var google: GoogleOAuth.Endpoints = .live
        var googleBuiltInApp: GoogleOAuth.BuiltInApp?
        var microsoft: MicrosoftOAuth.Endpoints = .live
        var googleWorkspaceTransport: any ConnectorHTTPTransport = GoogleWorkspaceTransport()
        var microsoftBuiltInApp: MicrosoftOAuth.BuiltInApp?
        var gitHubClientID: String?
        var gitHub: GitHubDeviceSignIn.Endpoints = .live
        var copyToClipboard: @MainActor (String) -> Void = { _ in }
        var gitHubPollSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var refreshRetrySleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var timeZone: @Sendable () -> TimeZone = { .current }
        var xcodeBridge: @Sendable () -> URL? = { nil }
        var stdioLauncher: @Sendable (URL) -> any MCPStdioLaunching = { ProcessMCPStdioLauncher(executable: $0) }
        var mailSockets: any MailSocketOpening = LiveMailSockets()
        var programLauncher: @Sendable (ConnectorProgramLaunch) -> any MCPStdioLaunching = {
            ProcessMCPStdioLauncher(executable: $0.executable, arguments: $0.arguments, environment: $0.environment,
                                    directory: $0.directory)
        }
        var locateProgram: @Sendable (String) -> URL? = { ConnectorPrograms.locate($0, home: FileManager.default.homeDirectoryForCurrentUser) }
        var home: URL = FileManager.default.homeDirectoryForCurrentUser
        var programFolders: URL = FileManager.default.temporaryDirectory.appending(path: "YardletConnectorPrograms", directoryHint: .isDirectory)
        var programStartTimeout: Duration = .seconds(180)
        var toolCallLimit: Duration = AgentToolTimeLimits.connectorCall
        var toolRetrySleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var registries: MCPRegistryClient.Endpoints?
        var macData: (any MacDataStoring)?
        var appStoreConnect: URL = AppStoreConnectAPI.liveBase
        var es256: (any ES256Signing)?
    }

    struct ServiceAccount: Identifiable, Equatable {
        var id: UUID
        var provider: ConnectorAccountProvider
        var address: String?
        var services: [ConnectorRecord]

        func record(_ service: LocalConnectorService) -> ConnectorRecord? {
            services.first { $0.localService == service }
        }

        var enabled: Set<LocalConnectorService> { Set(services.filter { $0.googleAgentDisabled != true }.compactMap(\.localService)) }
    }

    enum Activity: Equatable, Sendable {
        case connecting
        case waitingForBrowser
    }

    private(set) var connectors: [ConnectorRecord] {
        didSet {
            keep { $0.save(connectors) }
            ConnectorToolLabels.shared.update(connectors)
            onToolsChanged?()
        }
    }
    private(set) var cannotReadSavedSettings = false
    @ObservationIgnored private var isUnread = false
    @ObservationIgnored private var takingSaved: Task<Void, Never>?
    private(set) var activity: [UUID: Activity] = [:]
    private(set) var failures: [UUID: String] = [:]
    private(set) var offInTasks: ConnectorTaskChoices {
        didSet {
            keep { $0.saveTaskChoices(offInTasks) }
            onToolsChanged?()
        }
    }
    @ObservationIgnored var onToolsChanged: (@MainActor () -> Void)?
    private(set) var nativeInventory: [NativeMCPInventoryEntry] = []
    private(set) var googleAppClientID: String? {
        didSet { keep { $0.saveGoogleAppClientID(googleAppClientID) } }
    }

    var googleBuiltInApp: GoogleOAuth.BuiltInApp? { environment.googleBuiltInApp }

    var agentConnectors: [ConnectorRecord] { connectors.filter { $0.googleAgentDisabled != true } }

    var canSignInWithGoogle: Bool { googleAppClientID != nil }

    private(set) var microsoftApp: MicrosoftOAuth.App? {
        didSet { keep { $0.saveMicrosoftApp(microsoftApp) } }
    }

    var microsoftBuiltInApp: MicrosoftOAuth.BuiltInApp? { environment.microsoftBuiltInApp }

    var canSignInWithMicrosoft: Bool { microsoftApp != nil || microsoftBuiltInApp != nil }

    func canSignIn(with provider: ConnectorAccountProvider) -> Bool {
        switch provider {
        case .google: canSignInWithGoogle
        case .microsoft: canSignInWithMicrosoft
        }
    }

    func needsAccountApp(for record: ConnectorRecord) -> Bool {
        guard let provider = record.localService?.accountProvider else { return false }
        if provider == .google, record.googleOAuthClientID != nil { return false }
        return !canSignIn(with: provider)
    }

    func signInServices(_ provider: ConnectorAccountProvider) -> [LocalConnectorService] { provider.services }

    private(set) var deviceCodes: [UUID: String] = [:]
    var remoteXcodeDescription: String?
    @ObservationIgnored var onRemoteSetConnectorEnabled: ((UUID, Bool) -> Void)?
    @ObservationIgnored var onRemoteConnectorAction: ((UUID, RemoteConnectorAction) -> Void)?
    private(set) var remoteConnectorActions: [UUID: Set<RemoteConnectorAction>] = [:]
    private var remoteRemovalsKeepingSignIn: Set<UUID> = []

    var canSignInToGitHub: Bool { environment.gitHubClientID != nil }

    func signsInOnGitHub(_ record: ConnectorRecord) -> Bool {
        record.presetID == "github" && canSignInToGitHub && !record.usesRegisteredClient && record.authorization != .token
    }

    let registry: MCPRegistryDirectory

    @ObservationIgnored private(set) var environment: Environment
    @ObservationIgnored private var sessions: [UUID: ConnectorSession] = [:]
    @ObservationIgnored private var unreadCredentials: [UUID: String] = [:]
    @ObservationIgnored private var calendarUISessions: [UUID: OAuthAPISession] = [:]
    @ObservationIgnored private var mailboxUISessions: [UUID: OAuthAPISession] = [:]

    @ObservationIgnored private var accountSessions: [UUID: OAuthAPISession] = [:]
    @ObservationIgnored private var appStoreSessions: [UUID: AppStoreConnectSession] = [:]
    @ObservationIgnored private var imapSessions: [UUID: IMAPMailSession] = [:]
    @ObservationIgnored private var stdioClients: [UUID: MCPStdioClient] = [:]
    @ObservationIgnored private var connectTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var restarts: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var calendarSignIns: [UUID: Task<Void, Error>] = [:]
    @ObservationIgnored private var toolRefreshes: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingCredentialChange: Task<Void, Never>?
    @ObservationIgnored let appCalls = ConnectorAppCalls()
    @ObservationIgnored private var appViews: [(key: String, view: MCPAppView)] = []

    init(environment: Environment, saved: ConnectorSavedSettings? = nil) {
        self.environment = environment
        registry = MCPRegistryDirectory(client: environment.registries.map {
            MCPRegistryClient(endpoints: $0, http: environment.http, clientVersion: environment.clientVersion)
        }, now: environment.now)
        let saved = saved ?? environment.repository.loadSettings()
        connectors = saved.connectors
        offInTasks = saved.taskChoices
        googleAppClientID = saved.googleAppClientID
        microsoftApp = saved.microsoftApp
        cannotReadSavedSettings = !saved.canRead
        self.environment.repository.onKept = { [weak self] in self?.kept($0) }
        ConnectorToolLabels.shared.update(connectors)
        MailDraftReader.shared.set { [weak self] tool, arguments in
            await self?.mailDraftPreview(tool: tool, arguments: arguments)
        }
        if saved.canRead {
            settle(saved)
        } else {
            isUnread = true
            takeSavedLater()
        }
    }

    private func keep(_ save: (any ConnectorRepository) -> Void) {
        if isUnread { takeSavedLater() } else { save(environment.repository) }
    }

    private func takeSavedLater() {
        guard takingSaved == nil else { return }
        let repository = environment.repository
        takingSaved = Task { [weak self] in
            await repository.waitUntilReadable()
            self?.takingSaved = nil
            self?.takeSaved()
        }
    }

    private func takeSaved() {
        guard isUnread else { return }
        let saved = environment.repository.loadSettings()
        guard saved.canRead else { return }
        isUnread = false
        cannotReadSavedSettings = false
        var all = saved.connectors
        for var record in connectors {
            if let service = record.localService, service == .xcode || service.isMac,
               all.contains(where: { $0.localService == service }) { continue }
            let taken = Set(all.map(\.slug))
            if taken.contains(record.slug) { record.slug = ConnectorToolNaming.slug(for: record.slug, taken: taken) }
            all.append(record)
        }
        connectors = all
        offInTasks = saved.taskChoices.merging(offInTasks) { $0.union($1) }
        googleAppClientID = googleAppClientID ?? saved.googleAppClientID
        microsoftApp = microsoftApp ?? saved.microsoftApp
        settle(saved)
    }

    private func settle(_ saved: ConnectorSavedSettings) {
        if let builtIn = environment.googleBuiltInApp, googleAppClientID == builtIn.clientID {
            googleAppClientID = nil
            environment.repository.saveGoogleAppClientID(nil)
        }
        if let migrations = saved.googleMigrations {
            applyGoogleMigrations(migrations)
        } else if saved.connectors.contains(where: { $0.isGoogle && $0.googleUISignIn == nil }) {
            let credentials = googleCredentials
            let builtIn = googleBuiltInApp
            let reading = Task.detached { credentials.migrations(in: saved, builtIn: builtIn) }
            pendingCredentialChange = Task { [weak self] in
                let migrations = await reading.value
                self?.applyGoogleMigrations(migrations)
            }
        } else {
            applyGoogleMigrations([:])
        }
    }

    private var googleCredentials: GoogleAccountCredentials {
        GoogleAccountCredentials(store: environment.credentials.bound(to: ConnectorAccountProvider.google.credentialDestination),
                                 tokenEndpoint: environment.google.token, builtInClientID: environment.googleBuiltInApp?.clientID)
    }

    private func applyGoogleMigrations(_ migrations: [UUID: Result<GoogleAccountCredentials.Migration, Error>]) {
        for account in googleAccounts {
            guard let result = migrations[account.id] else { continue }
            let personal = account.services.compactMap(\.googleOAuthClientID).first
            switch result {
            case let .success(migration):
                for record in account.services {
                    update(record.id) {
                        $0.googleOAuthClientID = personal == googleBuiltInApp?.clientID ? nil : personal
                        if let endpoint = $0.localService?.workspaceEndpoints.first { $0.serverURL = endpoint.url }
                        $0.hasGoogleUISignIn = migration.calendar
                        $0.googleMailboxSignIn = migration.mailbox
                        if migration.builtIn && $0.googleAgentDisabled != true && $0.status != .notConnected {
                            $0.status = .signInRequired
                            $0.tools = []
                            $0.toolsUpdatedAt = nil
                        }
                    }
                }
            case let .failure(error):
                for record in account.services {
                    failures[record.id] = error.localizedDescription
                }
            }
        }
        for record in connectors where record.status == .connected && record.googleAgentDisabled != true
            && record.needsWorkspaceToolDiscovery && failures[record.id] == nil
            && (record.googleOAuthClientID != nil || googleAppClientID != nil) {
            refreshToolsIfStale(record)
        }
    }

    private func kept(_ saved: Bool) {
        if cannotReadSavedSettings == saved { cannotReadSavedSettings = !saved }
    }

    func finishSaving() {
        environment.repository.finishSaving()
    }

    func setNativeHomes(_ homes: @escaping @MainActor () -> [NativeMCPHome]) {
        environment.nativeHomes = homes
    }

    func record(_ id: UUID) -> ConnectorRecord? {
        connectors.first { $0.id == id }
    }

    @discardableResult
    func add(
        name: String,
        serverURL: URL,
        token: String? = nil,
        tokenHeader: String? = nil,
        tokenPrefix: String? = nil,
        client: (id: String, secret: String?)? = nil,
        preset: ConnectorPreset? = nil
    ) async throws -> ConnectorRecord {
        try Task.checkCancellation()
        if let service = preset?.localService, service == .xcode || service.isMac { return addLocal(service) }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? (preset?.name ?? serverURL.host() ?? "Connector") : trimmedName
        let matchingPreset = preset ?? ConnectorPreset.preset(for: serverURL)
            .flatMap { MCPServerAddress.canonical($0.serverURL) == MCPServerAddress.canonical(serverURL) ? $0 : nil }
        var record = ConnectorRecord(
            name: displayName,
            slug: ConnectorToolNaming.slug(for: displayName, taken: Set(connectors.map(\.slug))),
            serverURL: serverURL,
            presetID: matchingPreset?.id,
            scope: matchingPreset?.scope,
            authorizationParameters: matchingPreset.map { $0.authorizationParameters.isEmpty ? nil : $0.authorizationParameters } ?? nil,
            tokenQueryParameter: matchingPreset?.tokenQueryParameter,
            tokenHeader: tokenHeader.flatMap(Self.trimmed)
        )
        record.tokenPrefix = tokenPrefix
        if matchingPreset?.signIn == ConnectorPreset.SignIn.none { record.authorization = .none }
        let id = record.id
        let destination = record.credentialDestination
        if let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            try await saveCredential(.token(Self.prefixed(token, for: record)), for: id, at: destination)
            record.authorization = .token
        } else if let client, let clientID = Self.trimmed(client.id) {
            let secret = Self.trimmed(client.secret)
            try await saveCredential(.client(id: clientID, secret: secret), for: id, at: destination)
            record.oauthClientID = clientID
            record.authorization = .oauth
        }
        connectors.append(record)
        return record
    }

    private static func prefixed(_ token: String, for record: ConnectorRecord) -> String {
        guard let prefix = record.tokenPrefix, !token.lowercased().hasPrefix(prefix.lowercased()) else { return token }
        return prefix + token
    }

    func useToken(_ token: String, for id: UUID) async throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let record = record(id) else { return }
        try await keepTyped(.token(Self.prefixed(value, for: record)), for: id, at: record.credentialDestination)
        update(id) {
            $0.authorization = .token
            $0.oauthClientID = nil
        }
        connect(id)
    }

    func useRegisteredClient(id clientID: String, secret: String?, for id: UUID) async throws {
        guard let clientID = Self.trimmed(clientID), let record = record(id) else { return }
        try await keepTyped(.client(id: clientID, secret: Self.trimmed(secret)), for: id, at: record.credentialDestination)
        update(id) {
            $0.authorization = .oauth
            $0.oauthClientID = clientID
            $0.status = .signInRequired
        }
        connect(id)
    }

    private func keepTyped(_ credential: ConnectorCredential, for id: UUID, at destination: String) async throws {
        do {
            try await replaceCredential(credential, for: id, at: destination)
        } catch {
            if !Self.isCancellation(error), record(id) != nil {
                failures[id] = L10n.format("This couldn't be saved, so nothing was changed: %@", error.localizedDescription)
            }
            throw error
        }
    }

    func saveGoogleApp(clientID: String, secret: String?) async throws {
        guard let id = Self.trimmed(clientID) else { return }
        guard id != googleBuiltInApp?.clientID else { throw GoogleSignInError.noApp }
        let credential = ConnectorCredential.client(id: id, secret: Self.trimmed(secret))
        try await saveCredential(credential, for: GoogleOAuth.appCredentialID,
                                 at: ConnectorAccountProvider.google.credentialDestination)
        googleAppClientID = id
    }

    func removeGoogleApp() async throws {
        try await store { try $0.delete(GoogleOAuth.appCredentialID) }
        googleAppClientID = nil
    }

    func saveMicrosoftApp(clientID: String, tenant: String?) {
        guard let id = Self.trimmed(clientID) else { return }
        microsoftApp = MicrosoftOAuth.App(clientID: id, tenant: tenant)
    }

    func removeMicrosoftApp() {
        microsoftApp = nil
    }

    var gmailAccounts: [ConnectorRecord] {
        connectors.filter { $0.localService == .gmail }
    }

    var googleAccounts: [ServiceAccount] { accounts(.google) }

    var microsoftAccounts: [ServiceAccount] { accounts(.microsoft) }

    func accounts(_ provider: ConnectorAccountProvider) -> [ServiceAccount] {
        var order: [UUID] = []
        var groups: [UUID: [ConnectorRecord]] = [:]
        for record in connectors where record.localService?.accountProvider == provider {
            if groups[record.credentialID] == nil { order.append(record.credentialID) }
            groups[record.credentialID, default: []].append(record)
        }
        let rank = Dictionary(uniqueKeysWithValues: LocalConnectorService.allCases.enumerated().map { ($1, $0) })
        return order.map { id in
            let records = (groups[id] ?? []).sorted { rank[$0.localService!]! < rank[$1.localService!]! }
            return ServiceAccount(id: id, provider: provider, address: records.compactMap(\.account).first, services: records)
        }
    }

    func isShownInMailbox(_ account: ServiceAccount) -> Bool {
        guard account.provider == .google, let address = account.address?.lowercased() else { return false }
        if account.record(.gmail)?.googleMailboxSignIn == true { return true }
        return connectors.contains {
            $0.localService == .imapMail && $0.status == .connected && $0.account?.lowercased() == address
        }
    }

    var googleAccountsMissingFromMailbox: [ServiceAccount] {
        googleAccounts.filter { account in
            account.address != nil && account.enabled.contains(.gmail)
                && account.record(.gmail)?.status == .connected && !isShownInMailbox(account)
        }
    }

    private func account(_ accountID: UUID) -> ServiceAccount? {
        ConnectorAccountProvider.allCases.lazy.compactMap { [self] in accounts($0).first { $0.id == accountID } }.first
    }

    private func accountRecords(_ accountID: UUID) -> [ConnectorRecord] {
        connectors.filter { $0.signsInPerAccount && $0.credentialID == accountID }
    }

    @discardableResult
    func addGmailAccount() -> ConnectorRecord? {
        addAccount(services: [.gmail])?.services.first
    }

    @discardableResult
    func addAccount(services: Set<LocalConnectorService>) -> ServiceAccount? {
        guard let result = createAccount(services: services) else { return nil }
        connect(result.id)
        return result
    }

    private func createAccount(services: Set<LocalConnectorService>) -> ServiceAccount? {
        guard let provider = services.compactMap(\.accountProvider).first,
              services.allSatisfy({ $0.accountProvider == provider }) else { return nil }
        let chosen = signInServices(provider).filter(services.contains)
        var accountID: UUID?
        for service in chosen {
            let record = makeAccountRecord(service, address: nil, accountID: accountID)
            accountID = accountID ?? record.id
            connectors.append(record)
        }
        guard let accountID else { return nil }
        return accounts(provider).first { $0.id == accountID }
    }

    func addGoogleAccount(services: Set<LocalConnectorService>, clientID: String, secret: String?) async throws -> ServiceAccount? {
        guard services.allSatisfy(\.isGoogle), let account = createAccount(services: services) else { return nil }
        do {
            try await saveGoogleClient(account: account.id, clientID: clientID, secret: secret)
        } catch {
            removeAccount(account.id)
            throw error
        }
        connect(account.id)
        return self.account(account.id)
    }

    func saveGoogleClient(account id: UUID, clientID: String, secret: String?) async throws {
        guard let client = Self.trimmed(clientID), client != googleBuiltInApp?.clientID,
              let account = account(id), account.provider == .google else { throw GoogleSignInError.noApp }
        cancelConnect(account.services[0].id)
        await waitForConnection(account.services[0].id)
        await pendingCredentialChange?.value
        guard self.account(id) != nil, !Task.isCancelled else { throw CancellationError() }
        let credential = ConnectorCredential.client(id: client, secret: Self.trimmed(secret))
        try await googleStore { try $0.saveAgent(credential, for: id) }
        guard self.account(id) != nil else { throw CancellationError() }
        accountSessions[id] = nil
        for record in accountRecords(id) {
            update(record.id) {
                $0.googleOAuthClientID = client
                if $0.googleAgentDisabled != true { $0.status = .signInRequired }
            }
        }
    }

    func setService(_ service: LocalConnectorService, on: Bool, account accountID: UUID) async {
        guard let account = account(accountID), service.accountProvider == account.provider else { return }
        guard on else {
            guard let record = account.record(service), account.enabled.contains(service) else { return }
            if service.isGoogle {
                if account.enabled == [service] {
                    disconnect(record.id)
                    update(record.id) { $0.googleAgentDisabled = true }
                    await pendingCredentialChange?.value
                    return
                }
                if (service == .googleCalendar && record.hasGoogleUISignIn) || (service == .gmail && record.googleMailboxSignIn == true) {
                    update(record.id) {
                        $0.googleAgentDisabled = true
                        $0.status = .notConnected
                        $0.tools = []
                        $0.toolsUpdatedAt = nil
                    }
                    return
                }
            }
            remove(record.id)
            return
        }
        guard !account.enabled.contains(service) else { return }
        let record: ConnectorRecord
        if let retained = account.record(service) {
            update(retained.id) { $0.googleAgentDisabled = nil }
            record = retained
        } else {
            record = makeAccountRecord(service, address: account.address, accountID: accountID)
            connectors.append(record)
        }
        let destination = account.provider.credentialDestination
        let stored = try? await store(at: destination) { try $0.load(accountID) }
        if var stored, stored.kind == .oauth, stored.refreshToken != nil,
           granted(account.provider, stored, of: [service]).contains(service), account.address != nil {
            if account.provider == .microsoft {
                stored.refreshScope = MicrosoftOAuth.scope(for: account.enabled.union([service]))
                let updated = stored
                try? await store(at: destination) { try $0.save(updated, for: accountID) }
                accountSessions[accountID] = nil
            }
            update(record.id) {
                $0.status = .connected
                if !service.usesWorkspaceMCP { $0.toolsUpdatedAt = environment.now() }
            }
            if service.usesWorkspaceMCP { await refreshWorkspaceTools(record) }
        } else {
            connect(record.id)
        }
    }

    func removeAccount(_ accountID: UUID) {
        for record in accountRecords(accountID) { remove(record.id) }
    }

    private func makeAccountRecord(_ service: LocalConnectorService, address: String?, accountID: UUID?) -> ConnectorRecord {
        let taken = Set(connectors.map(\.slug))
        let base = if let address, taken.contains(service.slugBase) {
            "\(service.slugBase) \(address.split(separator: "@").first.map(String.init) ?? address)"
        } else {
            service.slugBase
        }
        var record = ConnectorRecord(
            name: service.name,
            slug: ConnectorToolNaming.slug(for: base, taken: taken),
            serverURL: service.isMicrosoft ? environment.microsoft.address(for: service) : environment.google.base(for: service),
            authorization: .oauth,
            presetID: service.presetID,
            scope: service.scopes.joined(separator: " "),
            localService: service,
            account: address,
            accountSignInID: accountID
        )
        if service.isGoogle {
            let existing = accountID.flatMap { accountRecords($0).first }
            record.googleOAuthClientID = existing?.googleOAuthClientID
            record.hasGoogleUISignIn = existing?.hasGoogleUISignIn == true
            record.googleMailboxSignIn = existing?.googleMailboxSignIn
        }
        return record
    }

    private func granted(_ provider: ConnectorAccountProvider, _ credential: ConnectorCredential?,
                         of services: [LocalConnectorService]) -> Set<LocalConnectorService> {
        switch provider {
        case .google:
            guard let clientID = credential?.clientID, clientID != googleBuiltInApp?.clientID else { return [] }
            return GoogleOAuth.grantedServices(credential?.scope, of: GoogleOAuth.services(
                services, clientID: credential?.clientID, builtIn: environment.googleBuiltInApp))
        case .microsoft: return MicrosoftOAuth.grantedServices(credential?.scope, of: services)
        }
    }

    private func ownAppOnly(_ provider: ConnectorAccountProvider, _ credential: ConnectorCredential?,
                            of services: [LocalConnectorService]) -> [LocalConnectorService] {
        guard provider == .google else { return [] }
        let served = GoogleOAuth.services(services, clientID: credential?.clientID, builtIn: environment.googleBuiltInApp)
        return services.filter { !served.contains($0) }
    }

    private func replaceCredential(_ credential: ConnectorCredential, for id: UUID, at destination: String) async throws {
        cancelConnect(id)
        await connectTasks[id]?.value
        await pendingCredentialChange?.value
        try await saveCredential(credential, for: id, at: destination)
        sessions[id] = nil
    }

    func setAuthentication(_ id: UUID, token: String?, tokenHeader: String?, clientID: String?, clientSecret: String?) async throws {
        await pendingCredentialChange?.value
        guard let record = record(id), record.localService == nil, record.program == nil, !isConnecting(id) else {
            throw CancellationError()
        }
        if let token = Self.trimmed(token) {
            let value = tokenHeader == nil ? Self.prefixed(token, for: record) : token
            try await saveCredential(.token(value), for: id, at: record.credentialDestination)
            guard self.record(id) != nil else {
                try await store { try $0.delete(id) }
                throw CancellationError()
            }
            update(id) {
                $0.authorization = .token
                $0.oauthClientID = nil
                if let tokenHeader {
                    $0.tokenHeader = Self.trimmed(tokenHeader)
                    $0.tokenPrefix = nil
                }
            }
        } else if let clientID = Self.trimmed(clientID) {
            try await saveCredential(.client(id: clientID, secret: Self.trimmed(clientSecret)), for: id,
                                     at: record.credentialDestination)
            guard self.record(id) != nil else {
                try await store { try $0.delete(id) }
                throw CancellationError()
            }
            update(id) {
                $0.authorization = .oauth
                $0.oauthClientID = clientID
                $0.tokenHeader = nil
                $0.tokenPrefix = nil
            }
        }
        sessions[id] = nil
    }

    func connect(_ id: UUID, signingInAgain: Bool = false) {
        guard let record = record(id) else { return }
        let key = taskKey(id)
        guard connectTasks[key] == nil else { return }
        connectTasks[key] = Task { [weak self] in
            if record.program != nil {
                await self?.performProgramConnect(id)
                return
            }
            switch record.localService {
            case let service? where service.accountProvider != nil:
                await self?.performAccountConnect(account: key, signingInAgain: signingInAgain)
            case let service?:
                await self?.performLocalConnect(id, service: service)
            case nil:
                await self?.performConnect(id, signingInAgain: signingInAgain)
            }
        }
    }

    private func taskKey(_ id: UUID) -> UUID {
        guard let record = record(id), record.signsInPerAccount else { return id }
        return record.credentialID
    }

    func reconnect(_ id: UUID) {
        guard let record = record(id) else { return }
        let refusedACall = record.authorization != .token && record.status == .signInRequired
        guard record.authorization == .oauth || refusedACall else { return connect(id) }
        let key = taskKey(id)
        let ending = connectTasks[key], calendar = calendarSignIns[key]
        cancelConnect(id)
        guard ending != nil || calendar != nil else { return connect(id, signingInAgain: true) }
        restarts[key] = Task { [weak self] in
            await ending?.value
            _ = await calendar?.result
            guard !Task.isCancelled, let self else { return }
            restarts[key] = nil
            connect(id, signingInAgain: true)
        }
    }

    func waitForConnection(_ id: UUID) async {
        await restarts[taskKey(id)]?.value
        await connectTasks[taskKey(id)]?.value
    }

    func isConnecting(_ id: UUID) -> Bool {
        connectTasks[taskKey(id)] != nil
    }

    func cancelConnect(_ id: UUID) {
        restarts.removeValue(forKey: taskKey(id))?.cancel()
        connectTasks[taskKey(id)]?.cancel()
        calendarSignIns[taskKey(id)]?.cancel()
    }

    func disconnect(_ id: UUID) {
        if let onRemoteConnectorAction {
            onRemoteConnectorAction(id, .disconnect)
            return
        }
        let key = taskKey(id)
        cancelConnect(id)
        forgetCredential(key, keepingClient: true)
        sessions[id] = nil
        accountSessions[key] = nil
        closeLocalServer(id)
        let affected = record(id)?.signsInPerAccount == true ? accountRecords(key).map(\.id) : [id]
        for other in affected {
            failures[other] = nil
            toolRefreshes.removeValue(forKey: other)?.cancel()
            appCalls.forget(connector: other)
            update(other) {
                $0.status = .notConnected
                $0.tools = []
                $0.workspaceToolEndpoints = nil
                $0.toolsUpdatedAt = nil
                $0.googleUISignInEnded = nil
                $0.googleMailboxSignInEnded = nil
            }
        }
    }

    func removalKeepsSignIn(_ id: UUID) -> Bool {
        if onRemoteConnectorAction != nil { return remoteRemovalsKeepingSignIn.contains(id) }
        let key = taskKey(id)
        return record(id)?.signsInPerAccount == true
            && connectors.contains { $0.id != id && $0.signsInPerAccount && $0.credentialID == key }
    }

    func remove(_ id: UUID) {
        if let onRemoteConnectorAction {
            onRemoteConnectorAction(id, .remove)
            return
        }
        let key = taskKey(id)
        if !removalKeepsSignIn(id) {
            cancelConnect(id)
            forgetCredential(key, keepingClient: false)
            accountSessions[key] = nil
            calendarUISessions[key] = nil
            mailboxUISessions[key] = nil
        }
        closeLocalServer(id)
        if record(id)?.program != nil {
            let folder = programFolder(id)
            Task.detached { await ConnectorPrograms.removeFolder(folder) }
        }
        toolRefreshes.removeValue(forKey: id)?.cancel()
        sessions[id] = nil
        failures[id] = nil
        activity[id] = nil
        appCalls.forget(connector: id)
        connectors.removeAll { $0.id == id }
        let pruned = offInTasks.compactMapValues { set -> Set<UUID>? in
            let rest = set.subtracting([id])
            return rest.isEmpty ? nil : rest
        }
        if pruned != offInTasks { offInTasks = pruned }
    }

    private func performConnect(_ id: UUID, signingInAgain: Bool) async {
        defer {
            connectTasks[id] = nil
            activity[id] = nil
            deviceCodes[id] = nil
        }
        await pendingCredentialChange?.value
        guard let record = record(id) else { return }
        guard !record.needsSetupBeforeConnecting || signsInOnGitHub(record) else {
            failures[id] = ConnectorOAuthError.noDynamicRegistration.errorDescription
            return
        }
        failures[id] = nil
        activity[id] = .connecting
        let session = session(for: record)
        do {
            var tools: [ToolJSON] = []
            let stored = try await storedCredential(of: record)
            if signingInAgain {
                try await signInAndUse(record, challenge: await challengeWithoutToken(record), session: session)
                tools = try await session.listTools()
            } else if record.usesRegisteredClient, stored?.kind != .oauth {
                try await signInAndUse(record, challenge: nil, session: session)
                tools = try await session.listTools()
            } else {
                do {
                    tools = try await session.listTools()
                    if record.authorization == .unknown, stored == nil {
                        update(id) { $0.authorization = .none }
                    }
                } catch ConnectorSession.Failure.signInRequired(let challenge) {
                    guard record.authorization != .token else { throw ConnectorSession.Failure.signInRequired(challenge) }
                    try await signInAndUse(record, challenge: challenge, session: session)
                    tools = try await session.listTools()
                }
            }
            let icons = await session.serverIcons()
            try Task.checkCancellation()
            update(id) {
                $0.status = .connected
                $0.tools = tools
                $0.toolsUpdatedAt = environment.now()
                $0.serverIcons = icons.isEmpty ? nil : icons
            }
        } catch let error where Self.isCancellation(error) {
            ConnectorSignInContext.onCancel?()
            return
        } catch {
            if Task.isCancelled { return }
            failures[id] = message(for: error, connector: record)
            if case ConnectorSession.Failure.credentialUnreadable = error { unreadCredentials[id] = failures[id] }
            if case ConnectorSession.Failure.signInRequired = error, self.record(id)?.status == .connected {
                update(id) { $0.status = .signInRequired }
            }
        }
    }

    private func storedCredential(of record: ConnectorRecord) async throws -> ConnectorCredential? {
        let id = record.id
        do {
            return try await store(at: record.credentialDestination) { try $0.load(id) }
        } catch {
            throw ConnectorSession.Failure.credentialUnreadable(
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func challengeWithoutToken(_ record: ConnectorRecord) async -> BearerChallenge? {
        let client = MCPHTTPClient(endpoint: record.serverURL, transport: environment.http,
                                   clientVersion: environment.clientVersion)
        do {
            _ = try await client.listTools()
        } catch MCPHTTPError.unauthorized(let challenge) {
            return challenge
        } catch {}
        return nil
    }

    private func signInAndUse(_ record: ConnectorRecord, challenge: BearerChallenge?, session: ConnectorSession) async throws {
        let credential = try await signIn(record, challenge: challenge)
        let id = record.id
        try await saveCredential(credential, for: id, at: record.credentialDestination)
        await session.use(credential)
        try Task.checkCancellation()
        update(id) { $0.authorization = .oauth }
    }

    private func signIn(_ record: ConnectorRecord, challenge: BearerChallenge?) async throws -> ConnectorCredential {
        guard let userAgent = ConnectorSignInContext.userAgent ?? environment.userAgent else {
            throw ConnectorOAuthError.cannotOpenBrowser
        }
        if signsInOnGitHub(record), let clientID = environment.gitHubClientID {
            return try await signInOnGitHub(record, clientID: clientID, userAgent: userAgent)
        }
        let http = environment.http
        var plan = try await ConnectorOAuth.discover(serverURL: record.serverURL, challenge: challenge, http: http)
        if let scope = record.scope, !scope.isEmpty { plan.scope = scope }
        try await confirmSignInPage(plan.server.authorizationEndpoint, for: record, userAgent: userAgent)
        let id = record.id
        let registered: OAuthClient? = if record.usesRegisteredClient {
            try await store(at: record.credentialDestination) { try $0.load(id) }.flatMap { credential in
                credential.clientID.map {
                    ConnectorOAuth.registeredClient(id: $0, secret: credential.clientSecret, server: plan.server)
                }
            } ?? ConnectorOAuth.registeredClient(id: record.oauthClientID ?? "", secret: nil, server: plan.server)
        } else {
            nil
        }
        let state = ConnectorOAuth.randomToken()
        let loopback = try await userAgent.startLoopback(
            port: registered == nil ? nil : ConnectorOAuth.registeredClientRedirectPort, state: state)
        defer { loopback.stop() }
        let client: OAuthClient = if let registered {
            registered
        } else {
            try await ConnectorOAuth.register(with: plan.server, redirectURI: loopback.redirectURI, http: http)
        }
        let verifier = ConnectorOAuth.randomToken()
        let url = ConnectorOAuth.authorizationURL(
            plan: plan,
            client: client,
            redirectURI: loopback.redirectURI,
            state: state,
            codeChallenge: ConnectorOAuth.codeChallenge(for: verifier, sha256: environment.sha256),
            extraParameters: record.authorizationParameters ?? [:]
        )
        activity[record.id] = .waitingForBrowser
        guard await userAgent.open(url) else { throw ConnectorOAuthError.cannotOpenBrowser }
        let callback = try await Self.withTimeout(environment.signInTimeout) { try await loopback.callback() }
        activity[record.id] = .connecting
        let code = try ConnectorOAuth.code(fromCallback: callback, expectedState: state)
        return try await ConnectorOAuth.exchange(
            code: code, verifier: verifier, plan: plan, client: client,
            redirectURI: loopback.redirectURI, http: http, now: environment.now()
        )
    }

    private func confirmSignInPage(_ page: URL, for record: ConnectorRecord, userAgent: any OAuthUserAgent) async throws {
        guard let confirmation = ConnectorSignInConfirmation(connector: record.displayName, serverURL: record.serverURL,
                                                             signInPage: page) else { return }
        if let preset = record.presetID.flatMap(ConnectorPreset.preset(id:)),
           preset.vouchesForSignIn(on: confirmation.signInHost, serverURL: record.serverURL) { return }
        let approval = ConnectorRecord.ApprovedSignIn(server: MCPServerAddress.canonical(record.serverURL),
                                                      signInHost: confirmation.signInHost)
        guard self.record(record.id)?.approvedSignIn != approval else { return }
        guard await userAgent.confirm(confirmation) else { throw ConnectorOAuthError.declined }
        try Task.checkCancellation()
        update(record.id) { $0.approvedSignIn = approval }
    }

    private func signInOnGitHub(_ record: ConnectorRecord, clientID: String,
                                userAgent: any OAuthUserAgent) async throws -> ConnectorCredential {
        let http = environment.http
        let endpoints = environment.gitHub
        let code = try await GitHubDeviceSignIn.requestCode(clientID: clientID, endpoints: endpoints, http: http)
        deviceCodes[record.id] = code.userCode
        defer { deviceCodes[record.id] = nil }
        if ConnectorSignInContext.userAgent == nil { environment.copyToClipboard(code.userCode) }
        activity[record.id] = .waitingForBrowser
        guard await userAgent.open(code.verificationURI) else { throw ConnectorOAuthError.cannotOpenBrowser }
        let now = environment.now
        let credential = try await GitHubDeviceSignIn.waitForToken(
            clientID: clientID, code: code, endpoints: endpoints, http: http,
            sleep: environment.gitHubPollSleep, now: now)
        activity[record.id] = .connecting
        return credential
    }

    private static func withTimeout<T: Sendable>(
        _ timeout: Duration,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ConnectorOAuthError.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func performAccountConnect(account accountID: UUID, signingInAgain: Bool) async {
        defer {
            connectTasks[accountID] = nil
            for record in accountRecords(accountID) { activity[record.id] = nil }
        }
        await pendingCredentialChange?.value
        let records = accountRecords(accountID).filter { $0.googleAgentDisabled != true }
        guard let first = records.first, let provider = first.localService?.accountProvider else { return }
        let address = records.compactMap(\.account).first
        let services = records.compactMap(\.localService)
        for record in records {
            failures[record.id] = nil
            activity[record.id] = .connecting
        }
        let session = accountSession(for: first)
        let destination = provider.credentialDestination
        do {
            var credential = try await store(at: destination) { try $0.load(accountID) }
            var signedIn: ConnectorCredential?
            let wanted = Set(signInServices(provider)).intersection(services)
            if signingInAgain || credential?.kind != .oauth || credential?.refreshToken == nil
                || !wanted.isSubset(of: granted(provider, credential, of: services)) {
                signedIn = try await signIn(provider, account: accountID, address: address, services: services)
                credential = signedIn
            }
            let granted = granted(provider, credential, of: services)
            guard !granted.isEmpty else {
                let held = ownAppOnly(provider, credential, of: services)
                throw held.isEmpty ? Self.scopeNotGranted(provider, services) : GoogleSignInError.needsOwnApp(held)
            }
            var reading = session
            if let signedIn {
                reading = OAuthAPISession(id: accountID, credentials: InMemoryConnectorCredentialStore(),
                                          http: environment.http, now: environment.now)
                await reading.use(signedIn)
            }
            let identity = try await accountAddress(provider, session: reading, granted: granted)
            if let address, address.lowercased() != identity.lowercased() {
                let text = if ConnectorSignInContext.userAgent != nil {
                    L10n.string("The service signed in to a different account. Reconnect and choose the original account.")
                } else { switch provider {
                case .google: L10n.format("Google signed in %@, not %@. Reconnect and choose %@.", identity, address, address)
                case .microsoft: L10n.format("Microsoft signed in %@, not %@. Reconnect and choose %@.", identity, address, address)
                } }
                for record in accountRecords(accountID) { failures[record.id] = text }
                return
            }
            if let signedIn {
                try Task.checkCancellation()
                if provider == .google {
                    try await googleStore { try $0.saveAgent(signedIn, for: accountID) }
                } else {
                    try await saveCredential(signedIn, for: accountID, at: destination)
                }
                await session.use(signedIn)
            }
            try Task.checkCancellation()
            let target = try await settleAccount(accountID, provider: provider, address: identity, credential: credential)
            ConnectorSignInContext.onAccountSettled?(target)
        } catch let error where Task.isCancelled || Self.isCancellation(error) {
            ConnectorSignInContext.onCancel?()
            if address == nil, restarts[accountID] == nil {
                for record in accountRecords(accountID) where record.account == nil { remove(record.id) }
            }
            return
        } catch OAuthAPISession.Failure.signInRequired {
            for record in accountRecords(accountID) where record.googleAgentDisabled != true {
                update(record.id) { $0.status = .signInRequired }
            }
        } catch {
            let text = message(for: error, connector: first)
            for record in accountRecords(accountID) { failures[record.id] = text }
        }
    }

    private static func scopeNotGranted(_ provider: ConnectorAccountProvider, _ services: [LocalConnectorService]) -> Error {
        switch provider {
        case .google: GoogleSignInError.scopeNotGranted(services)
        case .microsoft: MicrosoftSignInError.scopeNotGranted(services)
        }
    }

    private func accountAddress(_ provider: ConnectorAccountProvider, session: OAuthAPISession,
                                granted: Set<LocalConnectorService>) async throws -> String {
        let address: String?
        switch provider {
        case .microsoft:
            let me = try await GraphAPI(base: environment.microsoft.graph, session: session)
                .get(["me"], [URLQueryItem(name: "$select", value: "mail,userPrincipalName")])
            address = me["mail"]?.stringValue ?? me["userPrincipalName"]?.stringValue
        case .google where granted.contains(.gmail):
            address = try await GmailAPI(base: environment.google.gmailAPI, session: session).profile()["emailAddress"]?.stringValue
        case .google where granted.contains(.googleCalendar):
            address = try await GoogleREST(base: environment.google.calendarAPI, session: session)
                .get(["users", "me", "calendarList", "primary"])["id"]?.stringValue
        case .google where granted.contains(.googleDrive):
            address = try await GoogleREST(base: environment.google.driveAPI, session: session)
                .get(["about"], [URLQueryItem(name: "fields", value: "user(emailAddress)")])["user"]?["emailAddress"]?.stringValue
        case .google:
            address = try await GoogleREST(base: environment.google.userInfo, session: session).get([])["email"]?.stringValue
        }
        guard let address, !address.isEmpty else { throw GoogleREST.Failure.unreadableAnswer }
        return address
    }

    private func settleAccount(_ accountID: UUID, provider: ConnectorAccountProvider, address: String,
                               credential: ConnectorCredential?) async throws -> UUID {
        try Task.checkCancellation()
        let records = accountRecords(accountID)
        var target = accountID
        if records.allSatisfy({ $0.account == nil }),
           let existing = accounts(provider).first(where: { $0.id != accountID && $0.address?.lowercased() == address.lowercased() }) {
            let destination = provider.credentialDestination
            let targetID = existing.id
            if let credential = try await store(at: destination, { try $0.load(accountID) }) {
                if provider == .google {
                    guard account(targetID) != nil else { throw CancellationError() }
                    try await googleStore { try $0.saveAgent(credential, for: targetID) }
                } else { try await saveCredential(credential, for: existing.id, at: destination) }
            }
            try await store { try $0.delete(accountID) }
            guard let existing = account(targetID) else { throw CancellationError() }
            let records = accountRecords(accountID)
            accountSessions[accountID] = nil
            accountSessions[existing.id] = nil
            for record in records {
                if let service = record.localService, existing.record(service) != nil {
                    connectors.removeAll { $0.id == record.id }
                } else {
                    update(record.id) { $0.accountSignInID = existing.id }
                }
            }
            if provider == .google {
                let client = records.compactMap(\.googleOAuthClientID).first
                let ui = existing.services.contains(where: \.hasGoogleUISignIn)
                let mailbox = existing.services.contains { $0.googleMailboxSignIn == true }
                for record in accountRecords(existing.id) {
                    update(record.id) {
                        $0.googleOAuthClientID = client
                        $0.hasGoogleUISignIn = ui
                        $0.googleMailboxSignIn = mailbox
                        if records.contains(where: { $0.localService == record.localService }) { $0.googleAgentDisabled = nil }
                    }
                }
            }
            target = existing.id
        }
        let services = accountRecords(target).compactMap(\.localService)
        let granted = granted(provider, credential, of: services)
        let held = ownAppOnly(provider, credential, of: services)
        for id in accountRecords(target).map(\.id) {
            guard let record = record(id), record.googleAgentDisabled != true, let service = record.localService else { continue }
            let firstSignIn = record.account == nil
            update(record.id) {
                $0.account = $0.account ?? address
                $0.status = granted.contains(service) ? .connected : .signInRequired
                if granted.contains(service), !service.usesWorkspaceMCP { $0.toolsUpdatedAt = environment.now() }
                if held.contains(service) { $0.toolsUpdatedAt = nil }
            }
            let reason: Error? = granted.contains(service) ? nil
                : held.contains(service) ? GoogleSignInError.needsOwnApp(held) : Self.scopeNotGranted(provider, [service])
            failures[record.id] = (reason as? LocalizedError)?.errorDescription
            if granted.contains(service), service.usesWorkspaceMCP {
                await refreshWorkspaceTools(record)
                try Task.checkCancellation()
            }
            if firstSignIn, record.slug != service.slugBase {
                let local = address.split(separator: "@").first.map(String.init) ?? address
                let taken = Set(connectors.filter { $0.id != record.id }.map(\.slug))
                let slug = ConnectorToolNaming.slug(for: "\(service.slugBase) \(local)", taken: taken)
                update(record.id) { $0.slug = slug }
            }
        }
        return target
    }

    private func signIn(_ provider: ConnectorAccountProvider, account accountID: UUID, address: String?,
                        services: [LocalConnectorService], calendarUI: Bool = false) async throws -> ConnectorCredential {
        guard let userAgent = ConnectorSignInContext.userAgent ?? environment.userAgent else {
            throw ConnectorOAuthError.cannotOpenBrowser
        }
        let plan: OAuthPlan
        let client: OAuthClient
        let parameters: [String: String]
        switch provider {
        case .google:
            let app: (id: String, secret: String?)
            let scope: String
            if calendarUI, let builtIn = googleBuiltInApp {
                app = (builtIn.clientID, builtIn.clientSecret)
                scope = GoogleOAuth.calendarUIScope
            } else {
                let personal = accountRecords(accountID).compactMap(\.googleOAuthClientID).first
                let id = personal == nil ? GoogleOAuth.appCredentialID : accountID
                let saved = try await store(at: provider.credentialDestination) { try $0.load(id) }
                guard !calendarUI, let clientID = personal ?? googleAppClientID, saved?.clientID == clientID,
                      clientID != googleBuiltInApp?.clientID else { throw GoogleSignInError.noApp }
                app = (clientID, saved?.clientSecret)
                scope = GoogleOAuth.scope(for: services)
            }
            plan = GoogleOAuth.plan(scope: scope, endpoints: environment.google)
            client = ConnectorOAuth.registeredClient(id: app.id, secret: app.secret, server: plan.server)
            var extra = GoogleOAuth.authorizationParameters(account: address)
            if calendarUI { extra.removeValue(forKey: "include_granted_scopes") }
            parameters = extra
        case .microsoft:
            let app = microsoftApp ?? environment.microsoftBuiltInApp.map { MicrosoftOAuth.App(clientID: $0.clientID, tenant: nil) }
            guard let app else { throw MicrosoftSignInError.noApp }
            plan = MicrosoftOAuth.plan(scope: MicrosoftOAuth.scope(for: services), endpoints: environment.microsoft,
                                       tenant: app.tenant)
            client = ConnectorOAuth.registeredClient(id: app.clientID, secret: nil, server: plan.server)
            parameters = MicrosoftOAuth.authorizationParameters(account: address)
        }
        let state = ConnectorOAuth.randomToken()
        let loopback = try await userAgent.startLoopback(port: ConnectorOAuth.registeredClientRedirectPort, state: state)
        defer { loopback.stop() }
        let verifier = ConnectorOAuth.randomToken()
        let url = ConnectorOAuth.authorizationURL(
            plan: plan,
            client: client,
            redirectURI: loopback.redirectURI,
            state: state,
            codeChallenge: ConnectorOAuth.codeChallenge(for: verifier, sha256: environment.sha256),
            extraParameters: parameters
        )
        for record in accountRecords(accountID) { activity[record.id] = .waitingForBrowser }
        guard await userAgent.open(url) else { throw ConnectorOAuthError.cannotOpenBrowser }
        let callback = try await Self.withTimeout(environment.signInTimeout) { try await loopback.callback() }
        for record in accountRecords(accountID) { activity[record.id] = .connecting }
        let code = try ConnectorOAuth.code(fromCallback: callback, expectedState: state)
        var credential = try await ConnectorOAuth.exchange(
            code: code, verifier: verifier, plan: plan, client: client,
            redirectURI: loopback.redirectURI, http: environment.http, now: environment.now()
        )
        guard credential.refreshToken?.isEmpty == false else {
            throw provider == .google ? GoogleSignInError.noRefreshToken : MicrosoftSignInError.noRefreshToken
        }
        if provider == .microsoft { credential.refreshScope = plan.scope }
        let allowed = calendarUI ? GoogleOAuth.grantedServices(credential.scope, of: [.googleCalendar]) : granted(provider, credential, of: services)
        guard !allowed.isEmpty else {
            throw Self.scopeNotGranted(provider, services)
        }
        return credential
    }

    func accountSession(for record: ConnectorRecord) -> OAuthAPISession {
        let accountID = record.credentialID
        if let session = accountSessions[accountID] { return session }
        let store: any ConnectorCredentialStoring = record.isGoogle ? googleCredentials.sessionStore(.agent)
            : environment.credentials.bound(to: record.credentialDestination)
        let session = OAuthAPISession(id: accountID, credentials: store,
                                      http: environment.http, now: environment.now)
        accountSessions[accountID] = session
        return session
    }

    private func callGoogleTool(_ record: ConnectorRecord, tool: String, arguments: ToolJSON) async -> AgentToolResult {
        let session = accountSession(for: record)
        let google = environment.google
        do {
            switch record.localService {
            case .googleAnalytics?:
                return try await GoogleAnalyticsToolRunner(admin: GoogleREST(base: google.analyticsAdminAPI, session: session),
                                                           data: GoogleREST(base: google.analyticsDataAPI, session: session))
                    .call(tool, arguments)
            case .googleAds?:
                return try await GoogleAdsToolRunner(base: google.adsAPI, session: session).call(tool, arguments)
            default:
                return .error("Unknown tool: \(tool)")
            }
        } catch OAuthAPISession.Failure.signInRequired {
            return googleSignInRequired(record)
        } catch let failure as GoogleREST.Failure {
            return .error("\(record.name): \(failure.localizedDescription)")
        } catch {
            return .error("Could not reach \(record.name): \(error.localizedDescription)")
        }
    }

    private func googleSignInRequired(_ record: ConnectorRecord) -> AgentToolResult {
        for other in accountRecords(record.credentialID) where other.googleAgentDisabled != true {
            update(other.id) { $0.status = .signInRequired }
        }
        return .error("\(record.displayName) needs the user to sign in again: Yardlet Settings → Connectors → "
            + "\(record.name) → Reconnect.")
    }

    private func callMicrosoftTool(_ record: ConnectorRecord, tool: String, arguments: ToolJSON,
                                   context: ConnectorToolContext) async -> AgentToolResult {
        let graph = GraphAPI(base: environment.microsoft.graph, session: accountSession(for: record))
        do {
            switch record.localService {
            case .outlookMail?:
                return try await OutlookMailToolRunner(api: graph, taskFolders: context.workspaceRoots, taskID: context.taskID)
                    .call(tool, arguments)
            case .outlookCalendar?:
                return try await OutlookCalendarToolRunner(api: graph, account: record.account, timeZone: environment.timeZone(),
                                                           now: environment.now)
                    .call(tool, arguments)
            case .oneDrive?:
                return try await OneDriveToolRunner(api: graph, http: environment.http).call(tool, arguments)
            case .teams?:
                return try await TeamsToolRunner(api: graph).call(tool, arguments)
            default:
                return .error("Unknown tool: \(tool)")
            }
        } catch OAuthAPISession.Failure.signInRequired {
            for other in accountRecords(record.credentialID) { update(other.id) { $0.status = .signInRequired } }
            return .error("\(record.displayName) needs the user to sign in again: Yardlet Settings → Connectors → "
                + "\(record.name) → Reconnect.")
        } catch let limit as ConnectorResponseLimit {
            return .error("\(record.name): \(limit.localizedDescription)")
        } catch let failure as GraphAPI.Failure {
            return .error("\(record.name): \(failure.localizedDescription)")
        } catch let problem as ConnectorToolArguments.Problem {
            return .error("\(record.name): \(problem.localizedDescription)")
        } catch {
            return .error("Could not reach \(record.name): \(error.localizedDescription)")
        }
    }

    func isAvailable(_ preset: ConnectorPreset) -> Bool {
        switch preset.localService {
        case .xcode?: environment.xcodeBridge() != nil
        case .appStoreConnect?: environment.es256 != nil
        default: true
        }
    }

    var installedLocalBridges: [(bridge: ConnectorLocalBridge, draft: ConnectorProgramDraft)] {
        ConnectorLocalBridge.installed(locate: environment.locateProgram, home: environment.home, connected: connectors)
    }

    var xcodeDescription: String? {
        if let remoteXcodeDescription { return remoteXcodeDescription }
        guard let bridge = environment.xcodeBridge() else { return nil }
        return XcodeBridge.version(of: bridge).map { "Xcode \($0)" } ?? "Xcode"
    }

    @discardableResult
    func addLocal(_ service: LocalConnectorService) -> ConnectorRecord {
        if let existing = connectors.first(where: { $0.localService == service }) { return existing }
        let record = ConnectorRecord(
            name: service.name,
            slug: ConnectorToolNaming.slug(for: service.slugBase, taken: Set(connectors.map(\.slug))),
            serverURL: service == .xcode ? environment.xcodeBridge() ?? service.address : service.address,
            authorization: .none,
            presetID: service.presetID,
            localService: service
        )
        connectors.append(record)
        return record
    }

    @discardableResult
    func addAppStoreConnectKey(privateKey pem: String, keyID: String, issuerID: String?) async throws -> ConnectorRecord {
        let key = try AppStoreConnectKey(id: keyID, issuer: issuerID, pem: pem, signer: environment.es256)
        if let existing = connectors.first(where: { $0.localService == .appStoreConnect && $0.account == key.id }) {
            try await replaceCredential(key.credential, for: existing.id, at: existing.credentialDestination)
            appStoreSessions[existing.id] = nil
            connect(existing.id)
            return existing
        }
        let record = ConnectorRecord(
            name: LocalConnectorService.appStoreConnect.name,
            slug: ConnectorToolNaming.slug(for: LocalConnectorService.appStoreConnect.slugBase, taken: Set(connectors.map(\.slug))),
            serverURL: environment.appStoreConnect,
            authorization: .token,
            presetID: LocalConnectorService.appStoreConnect.presetID,
            localService: .appStoreConnect,
            account: key.id
        )
        let id = record.id
        try await store(at: record.credentialDestination) { try $0.save(key.credential, for: id) }
        connectors.append(record)
        connect(id)
        return record
    }

    @discardableResult
    func addMailAccount(address: String, password: String, settings: MailServerSettings, name: String) async throws -> ConnectorRecord {
        try await IMAPMailSession.verify(settings, password: password, sockets: environment.mailSockets)
        try Task.checkCancellation()
        let credential = ConnectorCredential.password(password)
        if let existing = connectors.first(where: { $0.localService == .imapMail && $0.account?.lowercased() == address.lowercased() }) {
            try await replaceCredential(credential, for: existing.id, at: settings.credentialDestination)
            closeLocalServer(existing.id)
            update(existing.id) {
                $0.name = name
                $0.mailServer = settings
                $0.serverURL = IMAPMailSession.address(settings)
            }
            connect(existing.id)
            return existing
        }
        let service = LocalConnectorService.imapMail
        let taken = Set(connectors.map(\.slug))
        let base = taken.contains(service.slugBase)
            ? "\(service.slugBase) \(address.split(separator: "@").first.map(String.init) ?? address)" : service.slugBase
        let record = ConnectorRecord(
            name: name,
            slug: ConnectorToolNaming.slug(for: base, taken: taken),
            serverURL: IMAPMailSession.address(settings),
            authorization: .token,
            presetID: service.presetID,
            localService: service,
            account: address,
            mailServer: settings
        )
        let id = record.id
        try await store(at: record.credentialDestination) { try $0.save(credential, for: id) }
        connectors.append(record)
        connect(id)
        return record
    }

    func imapSession(_ record: ConnectorRecord) -> IMAPMailSession? {
        if let session = imapSessions[record.id] { return session }
        guard let settings = record.mailServer, let address = record.account else { return nil }
        let id = record.id
        let session = IMAPMailSession(id: id, address: address, settings: settings,
                                      credentials: environment.credentials.bound(to: record.credentialDestination),
                                      sockets: environment.mailSockets, refused: { @MainActor [weak self] in
                                          self?.update(id) { $0.status = .signInRequired }
                                          self?.failures[id] = L10n.string("The mail server refused the app password.")
                                      }, now: environment.now)
        imapSessions[record.id] = session
        return session
    }

    private func mailAccountRunner(_ record: ConnectorRecord, context: ConnectorToolContext = .init()) -> MailAccountToolRunner? {
        guard let address = record.account, let session = imapSession(record) else { return nil }
        let account = MailAccount(id: record.id, address: address, provider: .imap,
                                  connectorSlug: ConnectorToolNaming.accountToolPrefix(for: .imapMail, among: connectors),
                                  service: record.name)
        return MailAccountToolRunner(transport: IMAPMailTransport(session: session, account: account), account: account,
                                     taskFolders: context.workspaceRoots, taskID: context.taskID)
    }

    private func callMailAccountTool(_ record: ConnectorRecord, tool: String, arguments: ToolJSON,
                                     context: ConnectorToolContext) async -> AgentToolResult {
        guard let runner = mailAccountRunner(record, context: context) else {
            return .error("\(record.name) has no mail server settings; the user can add the account again in Yardlet Settings → Connectors.")
        }
        do {
            return try await runner.call(tool, arguments)
        } catch where (error as? MailFailure)?.kind == .signInRequired {
            return .error("\(record.displayName)'s mail server refused its app password: it was deleted or changed. The user can "
                + "add the account again in Yardlet Settings → Connectors → Mail (IMAP).")
        } catch let failure as MailFailure {
            return .error("\(record.name): \(failure.message)")
        } catch {
            return .error("Could not reach \(record.name): \(error.localizedDescription)")
        }
    }

    private func performLocalConnect(_ id: UUID, service: LocalConnectorService) async {
        defer {
            connectTasks[id] = nil
            activity[id] = nil
        }
        await pendingCredentialChange?.value
        guard let record = record(id) else { return }
        failures[id] = nil
        activity[id] = .connecting
        do {
            switch service {
            case .xcode:
                let tools = try await xcodeClient(record).listTools()
                update(id) {
                    $0.status = .connected
                    $0.tools = tools
                    $0.toolsUpdatedAt = environment.now()
                }
                return
            case .appStoreConnect:
                _ = try await appStoreConnectAPI(record).get(["v1", "apps"], [URLQueryItem(name: "limit", value: "1"),
                                                                              URLQueryItem(name: "fields[apps]", value: "name")])
            case .imapMail:
                guard let session = imapSession(record) else { throw MailFailure(kind: .unavailable, message: L10n.string("The account has no mail server settings.")) }
                try await session.check()
            default:
                guard let kind = MacDataToolRunner.kind(of: service) else { return }
                guard let store = environment.macData else { throw MacDataError.notAllowed(kind, .unavailable) }
                if store.access(kind) != .granted {
                    guard try await store.requestAccess(kind) else { throw MacDataError.notAllowed(kind, .denied) }
                }
            }
            update(id) {
                $0.status = .connected
                $0.toolsUpdatedAt = environment.now()
            }
        } catch let error where Self.isCancellation(error) {
            return
        } catch {
            if Task.isCancelled { return }
            failures[id] = localMessage(for: error, connector: record)
            if case AppStoreConnectSession.Failure.keyRefused = error { update(id) { $0.status = .signInRequired } }
        }
    }

    private func xcodeClient(_ record: ConnectorRecord) -> MCPStdioClient {
        if let client = stdioClients[record.id] { return client }
        let bridge = environment.xcodeBridge() ?? record.serverURL
        let client = MCPStdioClient(launcher: environment.stdioLauncher(bridge), clientVersion: environment.clientVersion)
        stdioClients[record.id] = client
        return client
    }

    private func appStoreConnectAPI(_ record: ConnectorRecord) -> AppStoreConnectAPI {
        let session = appStoreSessions[record.id] ?? AppStoreConnectSession(
            id: record.id, credentials: environment.credentials.bound(to: record.credentialDestination), http: environment.http,
            signer: environment.es256,
            now: environment.now)
        appStoreSessions[record.id] = session
        return AppStoreConnectAPI(base: record.serverURL, session: session)
    }

    private func closeLocalServer(_ id: UUID) {
        appStoreSessions[id] = nil
        if let session = imapSessions.removeValue(forKey: id) { Task { await session.close() } }
        if let client = stdioClients.removeValue(forKey: id) { Task { await client.close() } }
    }

    private func callAppStoreConnectTool(_ record: ConnectorRecord, tool: String, arguments: ToolJSON) async -> AgentToolResult {
        do {
            return try await AppStoreConnectToolRunner(api: appStoreConnectAPI(record)).call(tool, arguments)
        } catch AppStoreConnectSession.Failure.keyRefused {
            update(record.id) { $0.status = .signInRequired }
            failures[record.id] = L10n.string("App Store Connect refused the key.")
            return .error("App Store Connect refused \(record.displayName)'s key: it was revoked, or its key ID or issuer ID "
                + "is wrong. The user can add a key again in Yardlet Settings → Connectors → App Store Connect.")
        } catch let failure as AppStoreConnectAPI.Failure {
            return .error("\(record.name): \(failure.localizedDescription)")
        } catch {
            return .error("Could not reach \(record.name): \(error.localizedDescription)")
        }
    }

    private func callXcodeTool(_ record: ConnectorRecord, tool: String, arguments: ToolJSON) async -> AgentToolResult {
        do {
            return Self.toolResult(try await xcodeClient(record).callTool(name: tool, arguments: arguments), server: "Xcode")
        } catch let failure as MCPStdioError {
            if case .rpc(_, let message) = failure { return .error("Xcode: \(message)") }
            return .error("Xcode: \(failure.localizedDescription) Xcode's tools work while Xcode is open with a project and "
                + "Xcode Settings → Intelligence lets other agents use them.")
        } catch {
            return .error("Xcode: \(error.localizedDescription)")
        }
    }

    private func callMacTool(_ record: ConnectorRecord, service: LocalConnectorService, tool: String,
                             arguments: ToolJSON) async -> AgentToolResult {
        guard let store = environment.macData else {
            return .error("\(record.name) isn't available in this build of Yardlet.")
        }
        let runner = MacDataToolRunner(service: service, store: store, timeZone: environment.timeZone(), now: environment.now)
        do {
            return try await Task.detached { try await runner.call(tool, arguments) }.value
        } catch let failure as MacDataError {
            if case .notAllowed = failure { failures[record.id] = failure.localizedDescription }
            return .error("\(record.name): \(failure.localizedDescription)")
        } catch {
            return .error("\(record.name): \(error.localizedDescription)")
        }
    }

    private func localMessage(for error: Error, connector record: ConnectorRecord) -> String {
        switch error {
        case AppStoreConnectSession.Failure.keyRefused:
            L10n.string("App Store Connect refused the key. Check its key ID and, for a team key, the issuer ID.")
        case AppStoreConnectAPI.Failure.http(403, let message):
            L10n.format("App Store Connect doesn't let this key read apps: %@", message)
        case let failure as MCPStdioError where failure.localizedDescription.contains("Intelligence"):
            L10n.format("Xcode didn't answer: %@", failure.localizedDescription)
        case let failure as MCPStdioError:
            L10n.format("Xcode didn't answer: %@ Open Xcode with a project, and in Xcode Settings → Intelligence let other agents use Xcode's tools.",
                        failure.localizedDescription)
        default:
            message(for: error, connector: record)
        }
    }

    @discardableResult
    func addProgram(name: String, program: ConnectorProgram, spec: ConnectorProgramSpec) async throws -> ConnectorRecord {
        let id = UUID()
        let displayName = Self.trimmed(name) ?? program.package ?? program.program
        let record = ConnectorRecord(
            id: id,
            name: displayName,
            slug: ConnectorToolNaming.slug(for: displayName, taken: Set(connectors.map(\.slug))),
            serverURL: URL(string: "yardlet-program:\(id.uuidString.lowercased())")!,
            authorization: .none,
            program: program
        )
        try await store(at: record.credentialDestination) { try $0.save(.program(spec), for: id) }
        connectors.append(record)
        connect(id)
        return record
    }

    private func programFolder(_ id: UUID) -> URL {
        environment.programFolders.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func performProgramConnect(_ id: UUID) async {
        defer {
            connectTasks[id] = nil
            activity[id] = nil
        }
        await pendingCredentialChange?.value
        guard let record = record(id) else { return }
        failures[id] = nil
        activity[id] = .connecting
        do {
            let client = try await programClient(record)
            let tools = try await Self.withTimeout(environment.programStartTimeout) { try await client.listTools() }
            update(id) {
                $0.status = .connected
                $0.tools = tools
                $0.toolsUpdatedAt = environment.now()
            }
        } catch let error where Self.isCancellation(error) {
            if self.record(id)?.status != .connected { closeLocalServer(id) }
        } catch {
            if Task.isCancelled { return }
            closeLocalServer(id)
            failures[id] = programMessage(for: error, connector: record)
        }
    }

    private enum ProgramFailure: Error {
        case missingSpec
        case missingRuntime(String)
    }

    private func programClient(_ record: ConnectorRecord) async throws -> MCPStdioClient {
        if let client = stdioClients[record.id] { return client }
        guard let program = record.program else { throw ProgramFailure.missingSpec }
        let id = record.id
        guard let spec = try await store(at: record.credentialDestination, { try $0.load(id) })?.program else {
            throw ProgramFailure.missingSpec
        }
        if let client = stdioClients[id] { return client }
        guard let executable = environment.locateProgram(program.program) else {
            throw ProgramFailure.missingRuntime(program.missingRuntimeAdvice)
        }
        let folder = programFolder(id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let launch = ConnectorProgramLaunch(
            executable: executable,
            arguments: spec.arguments,
            environment: ConnectorPrograms.environment(executable: executable, folder: folder, values: spec.environment,
                                                       home: FileManager.default.homeDirectoryForCurrentUser),
            directory: folder
        )
        let client = MCPStdioClient(launcher: environment.programLauncher(launch), clientVersion: environment.clientVersion)
        stdioClients[id] = client
        return client
    }

    private func callProgramTool(_ record: ConnectorRecord, tool: String, arguments: ToolJSON) async -> AgentToolResult {
        do {
            return Self.toolResult(try await programClient(record).callTool(name: tool, arguments: arguments),
                                   server: record.name)
        } catch let failure as MCPStdioError {
            if case .rpc(_, let message) = failure { return .error("\(record.name): \(message)") }
            return .error("\(record.name): \(failure.localizedDescription)")
        } catch {
            return .error("\(record.name): \(programMessage(for: error, connector: record))")
        }
    }

    private func programMessage(for error: Error, connector record: ConnectorRecord) -> String {
        switch error {
        case ProgramFailure.missingRuntime(let advice): advice
        case ProgramFailure.missingSpec: L10n.string("Yardlet no longer has what this program starts with. Remove it and add it again.")
        case ConnectorOAuthError.timedOut: L10n.string("The program didn't answer within 3 minutes.")
        case let MCPStdioError.rpc(_, message): L10n.format("The program answered with an error: %@", message)
        case let MCPStdioError.exited(reason) where !reason.isEmpty: L10n.format("The program stopped: %@", reason)
        case let failure as MCPStdioError: failure.localizedDescription
        default: message(for: error, connector: record)
        }
    }

    static let hostScopeID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    func state(of record: ConnectorRecord, inTask taskID: UUID?, scope: ConnectorTaskScope?) -> ConnectorTaskState {
        if let bot = scope?.bot, !bot.allows(record) { return .off }
        if let scope {
            let address = MCPServerAddress.canonical(record.serverURL)
            if scope.nativeServerURLs.contains(address), !scope.yardletServedURLs.contains(address) { return .harnessHasIt }
            if let key = record.program?.key, scope.nativePrograms.contains(key) { return .harnessHasIt }
        }
        if !isOn(record.id) { return .off }
        if let taskID, offInTasks[taskID]?.contains(record.id) == true { return .off }
        return .on
    }

    func isOn(_ connectorID: UUID) -> Bool {
        offInTasks[Self.hostScopeID]?.contains(connectorID) != true
    }

    func setConnector(_ connectorID: UUID, on: Bool) {
        if let onRemoteSetConnectorEnabled {
            onRemoteSetConnectorEnabled(connectorID, on)
            return
        }
        setConnector(connectorID, on: on, inTask: Self.hostScopeID)
    }

    func isOn(_ connectorID: UUID, inTask taskID: UUID) -> Bool {
        isOn(connectorID) && offInTasks[taskID]?.contains(connectorID) != true
    }

    func applyRemoteConnectors(_ remoteConnectors: [RemoteConnectorInfo], cannotRead: Bool, xcodeDescription: String?) {
        var records: [ConnectorRecord] = []
        var nextActivity: [UUID: Activity] = [:]
        var nextFailures: [UUID: String] = [:]
        var disabled: Set<UUID> = []
        var nextActions: [UUID: Set<RemoteConnectorAction>] = [:]
        var keepingSignIn: Set<UUID> = []

        for info in remoteConnectors {
            guard let id = UUID(uuidString: info.id) else { continue }
            let localService = info.localService.flatMap(LocalConnectorService.init(rawValue:))
            let url = info.serverHost.flatMap { URL(string: "https://\($0)") }
                ?? localService?.address
                ?? URL(string: "https://connector.invalid")!
            let tools: [ToolJSON] = (0..<max(0, info.toolCount)).map { index in
                .object(["name": .string("tool_\(index)")])
            }
            let status = ConnectorRecord.Status(rawValue: info.status) ?? .notConnected
            let record = ConnectorRecord(
                id: id,
                name: info.name,
                slug: info.slug,
                serverURL: url,
                authorization: ConnectorRecord.Authorization(rawValue: info.authorization) ?? .unknown,
                status: status,
                tools: tools,
                toolsUpdatedAt: status == .connected || !tools.isEmpty ? Date() : nil,
                presetID: info.presetId,
                oauthClientID: info.usesRegisteredClient == true ? "remote" : nil,
                localService: localService,
                account: info.account,
                program: info.programSummary.map {
                    ConnectorProgram(runtime: .command, program: $0, package: nil, version: nil, origin: "")
                }
            )
            records.append(record)
            if info.activity == "connecting" { nextActivity[id] = .connecting }
            else if info.activity == "waitingForBrowser" { nextActivity[id] = .waitingForBrowser }
            if let failure = info.failure, !failure.isEmpty { nextFailures[id] = failure }
            if info.enabled == false { disabled.insert(id) }
            nextActions[id] = Set((info.actions ?? []).compactMap(RemoteConnectorAction.init(rawValue:)))
            if info.removalKeepsSignIn == true { keepingSignIn.insert(id) }
        }

        connectors = records
        cannotReadSavedSettings = cannotRead
        activity = nextActivity
        failures = nextFailures
        offInTasks = disabled.isEmpty ? [:] : [Self.hostScopeID: disabled]
        remoteXcodeDescription = xcodeDescription
        remoteConnectorActions = nextActions
        remoteRemovalsKeepingSignIn = keepingSignIn
    }

    func setConnector(_ connectorID: UUID, on: Bool, inTask taskID: UUID) {
        var set = offInTasks[taskID] ?? []
        if on { set.remove(connectorID) } else { set.insert(connectorID) }
        offInTasks[taskID] = set.isEmpty ? nil : set
    }

    static func scope(for session: SessionRecord, locations: HarnessModelSettingsLocations = .live()) -> ConnectorTaskScope {
        let folder = locations.folder(for: session.harness, connection: session.connection, scope: session.environmentScope)
        let loaded = NativeMCPInventory.loadedServers(
            harness: session.harness, configFolder: folder, workspaceURL: session.workspaceURL,
            originWorkspaceURL: session.originWorkspaceURL)
        let servers = loaded.compactMap(HarnessRemoteServer.init)
        return ConnectorTaskScope(harness: session.harness, nativeServerURLs: Set(servers.map(\.address)),
                                  nativeServers: servers, nativePrograms: Set(loaded.compactMap(\.programKey)))
    }

    func withYardletStandIns(_ scope: ConnectorTaskScope) -> ConnectorTaskScope {
        guard ConnectorTaskScope.canLeaveOutNativeServers(scope.harness) else { return scope }
        var scope = scope
        scope.yardletServedURLs = Set(connectors.filter { $0.status == .connected && $0.localService == nil }
            .map { MCPServerAddress.canonical($0.serverURL) }).intersection(scope.nativeServerURLs)
        return scope
    }

    func loadNativeInventory() async {
        let homes = environment.nativeHomes()
        nativeInventory = await Task.detached { NativeMCPInventory.read(homes) }.value
    }

    var importSuggestions: [ConnectorImportSuggestion] {
        ConnectorImportSuggestion.suggestions(from: nativeInventory, connected: agentConnectors)
    }

    var offersTools: Bool {
        connectors.contains { $0.googleAgentDisabled != true && $0.status == .connected }
    }

    func connectorTools(for context: ConnectorToolContext) async -> [ToolJSON] {
        var names = Set<String>()
        var tools: [ToolJSON] = []
        for owner in toolOwners(listedIn: context) {
            let exposed: [ToolJSON]
            switch owner {
            case .connector(let record):
                if record.localService == nil, record.program == nil, record.status == .connected { refreshToolsIfStale(record) }
                exposed = record.offeredTools.compactMap { Self.exposedTool($0, of: record) }
            case .accounts(let service, let records):
                let prefix = ConnectorToolNaming.accountToolPrefix(for: service, among: connectors)
                for record in records where record.status == .connected && service.usesWorkspaceMCP {
                    refreshToolsIfStale(record)
                    if record.needsWorkspaceToolDiscovery { await toolRefreshes[record.id]?.value }
                }
                let current = records.compactMap { self.record($0.id) }.filter {
                    (!service.usesWorkspaceMCP || $0.status == .connected)
                        && state(of: $0, inTask: context.taskID, scope: context.scope) == .on
                }
                exposed = sharedTools(service, records: current).compactMap { tool in
                    let accounts = current.filter { record in
                        !service.usesWorkspaceMCP || tool["name"]?.stringValue.flatMap { record.workspaceToolEndpoints?[$0] } != nil
                    }.compactMap(\.account)
                    guard !accounts.isEmpty else { return nil }
                    return Self.exposedTool(tool, of: service, prefix: prefix, accounts: accounts)
                }
            }
            for tool in exposed {
                guard let name = tool["name"]?.stringValue, names.insert(name).inserted else { continue }
                tools.append(tool)
            }
        }
        return tools
    }

    private func workspaceClient(for record: ConnectorRecord, tool: String) -> GoogleWorkspaceMCPClient? {
        guard let endpoint = record.workspaceToolEndpoints?[tool],
              record.localService?.workspaceEndpoints.contains(endpoint) == true else { return nil }
        return GoogleWorkspaceMCPClient(endpoint: endpoint.url, transport: environment.googleWorkspaceTransport)
    }

    func waitForInitialWorkspaceTools(for taskID: UUID, scope: ConnectorTaskScope) async {
        guard scope.harness == .claudeCode else { return }
        let needed = connectors.filter {
            $0.status == .connected && $0.googleAgentDisabled != true && $0.needsWorkspaceToolDiscovery
                && state(of: $0, inTask: taskID, scope: scope) == .on
        }
        guard !needed.isEmpty else { return }
        await pendingCredentialChange?.value
        for record in needed { await toolRefreshes[record.id]?.value }
    }

    func googleWorkspaceToolNames(for context: ConnectorToolContext) -> [String] {
        var names: [String] = []
        for case let .accounts(service, records) in toolOwners(listedIn: context) where service.usesWorkspaceMCP {
            let prefix = ConnectorToolNaming.accountToolPrefix(for: service, among: connectors)
            for tool in sharedTools(service, records: records) {
                if let name = tool["name"]?.stringValue {
                    names.append(ConnectorToolNaming.name(slug: prefix, tool: name))
                }
            }
        }
        return names
    }

    func readOnlyToolNames(for context: ConnectorToolContext) -> [String] {
        func readOnly(_ tool: ToolJSON) -> String? {
            guard tool["annotations"]?["readOnlyHint"] == .bool(true) else { return nil }
            return tool["name"]?.stringValue
        }
        var names: [String] = []
        for owner in toolOwners(listedIn: context) {
            switch owner {
            case .connector(let record):
                names += record.offeredTools.filter { MCPAppTool.isForModel($0) }.compactMap(readOnly)
                    .map { ConnectorToolNaming.name(slug: record.slug, tool: $0) }
            case .accounts(let service, let records):
                guard !service.usesWorkspaceMCP else { continue }
                let prefix = ConnectorToolNaming.accountToolPrefix(for: service, among: connectors)
                names += sharedTools(service, records: records).compactMap(readOnly)
                    .map { ConnectorToolNaming.name(slug: prefix, tool: $0) }
            }
        }
        return names
    }

    private func sharedTools(_ service: LocalConnectorService, records: [ConnectorRecord]) -> [ToolJSON] {
        if let tools = service.tools { return tools }
        var seen: Set<String> = []
        return records.flatMap(\.offeredTools).compactMap { tool in
            guard let name = tool["name"]?.stringValue, seen.insert(name).inserted else { return nil }
            return service == .gmail ? GmailWorkspaceMessage.exposedTool(tool) : tool
        }
    }

    @ObservationIgnored var googleWorkspaceResponder: @MainActor (UUID) -> GoogleWorkspaceMCPClient.Responder? = { _ in nil }

    func serviceNames(for context: ConnectorToolContext) -> [String] {
        var names: [String] = []
        for owner in toolOwners(listedIn: context) {
            let name = switch owner {
            case .connector(let record): record.localService?.name ?? record.name
            case .accounts(let service, _): service.name
            }
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    private enum ToolOwner {
        case connector(ConnectorRecord)
        case accounts(LocalConnectorService, [ConnectorRecord])
    }

    private func toolOwners(listedIn context: ConnectorToolContext?) -> [ToolOwner] {
        var owners: [ToolOwner] = []
        var accountsByService: [LocalConnectorService: [ConnectorRecord]] = [:]
        for record in connectors where record.googleAgentDisabled != true {
            if let context {
                guard record.status == .connected || (record.status == .signInRequired && record.toolsUpdatedAt != nil),
                      state(of: record, inTask: context.taskID, scope: context.scope) == .on else { continue }
            }
            guard let service = record.localService, service.sharesToolsAcrossAccounts else {
                owners.append(.connector(record))
                continue
            }
            if context != nil, service.usesWorkspaceMCP, record.status != .connected { continue }
            guard record.account != nil else { continue }
            if accountsByService[service] == nil { owners.append(.accounts(service, [])) }
            accountsByService[service, default: []].append(record)
        }
        return owners.map { owner in
            guard case .accounts(let service, _) = owner else { return owner }
            return .accounts(service, accountsByService[service] ?? [])
        }
    }

    func callConnectorTool(named name: String, arguments: ToolJSON, for context: ConnectorToolContext) async -> AgentToolResult? {
        await callConnectorTool(named: name, arguments: arguments, for: context, caller: .model)
    }

    func connectorToolFacts(named name: String, for context: ConnectorToolContext) -> ConnectorToolFacts? {
        guard let (owner, toolName) = owner(ofTool: name) else { return nil }
        let service: String, tool: ToolJSON?
        var account: String?
        var usesGoogleWorkspaceMCP = false
        switch owner {
        case .connector(let record):
            tool = record.offeredTools.first { $0["name"]?.stringValue == toolName }
            guard MCPAppTool.isForModel(tool) else { return nil }
            service = record.name
            account = record.account
        case .accounts(let accounts, let records):
            let enabled = records.filter {
                state(of: $0, inTask: context.taskID, scope: context.scope) == .on
                    && (!accounts.usesWorkspaceMCP || $0.status == .connected)
            }
            tool = sharedTools(accounts, records: enabled).first { $0["name"]?.stringValue == toolName }
            service = accounts.name
            usesGoogleWorkspaceMCP = accounts.usesWorkspaceMCP
        }
        let title = tool?["title"]?.stringValue ?? tool?["annotations"]?["title"]?.stringValue ?? toolName
        return ConnectorToolFacts(service: service, title: title,
                                  readOnly: tool?["annotations"]?["readOnlyHint"] == .bool(true), account: account,
                                  usesGoogleWorkspaceMCP: usesGoogleWorkspaceMCP)
    }

    enum ToolCaller: Equatable {
        case model
        case view
    }

    func callConnectorTool(named name: String, arguments: ToolJSON, for context: ConnectorToolContext,
                           caller: ToolCaller) async -> AgentToolResult? {
        guard let (owner, toolName) = owner(ofTool: name) else { return nil }
        let record: ConnectorRecord
        let calledArguments = arguments
        var arguments = arguments
        switch owner {
        case .connector(let only):
            record = only
            let listed = only.offeredTools.first { $0["name"]?.stringValue == toolName }
            switch caller {
            case .model where !MCPAppTool.isForModel(listed): return nil
            case .view where !MCPAppTool.isForViews(listed):
                return .failure("\(record.name) does not let its views call \(toolName).", .refused, retry: .no)
            default: break
            }
        case .accounts(let service, let accounts):
            let addresses = accounts.filter { state(of: $0, inTask: context.taskID, scope: context.scope) == .on }
                .compactMap(\.account)
            let tool = sharedTools(service, records: accounts).first { $0["name"]?.stringValue == toolName }
            if let failure = AgentToolArgumentCheck.failure(
                tool: name, arguments: arguments, schema: Self.accountInput(tool?["inputSchema"], of: service, accounts: addresses)) {
                return failure
            }
            let named = arguments[ConnectorToolNaming.accountArgument]?.stringValue ?? ""
            let visible = context.scope?.bot == nil ? accounts
                : accounts.filter { state(of: $0, inTask: context.taskID, scope: context.scope) == .on }
            guard let chosen = Self.record(forAccount: named, in: visible) else {
                if context.scope?.bot != nil {
                    return .failure("\(name) was not run: \(BotConnectorAccess.unavailable) account takes one of: "
                        + "\(addresses.joined(separator: ", ")).", .invalidArguments, retry: .withChanges,
                        details: ["accounts": .array(addresses.map(ToolJSON.string))])
                }
                let choices = addresses.isEmpty ? "None of its accounts is on for this task."
                    : "account takes one of: \(addresses.joined(separator: ", "))."
                let unknown = named.isEmpty ? "" : " Yardlet has no \(service.name) account \(named)."
                return .failure("\(name) was not run:\(unknown) \(choices)",
                                .invalidArguments, retry: .withChanges,
                                details: ["account": .string(named), "accounts": .array(addresses.map(ToolJSON.string))])
            }
            record = chosen
            if case .object(var fields) = arguments {
                fields[ConnectorToolNaming.accountArgument] = nil
                arguments = .object(fields)
            }
        }
        switch state(of: record, inTask: context.taskID, scope: context.scope) {
        case .on:
            break
        case .off where context.scope?.bot != nil:
            return .failure(BotConnectorAccess.unavailable, .refused, retry: .no)
        case .off:
            return .failure("\(record.displayName) is turned off for this task in Yardlet. The user can turn it on in the "
                + "composer's + → Connectors.", .refused, retry: .no)
        case .harnessHasIt:
            return .failure("This task's harness has its own \(record.name) server; use that one's tools.", .refused,
                            retry: .withChanges)
        }
        switch record.status {
        case .connected:
            break
        case .signInRequired:
            return .failure("\(record.displayName) needs the user to sign in again: Yardlet Settings → Connectors → "
                + "\(record.name). Once they have, the same tool works again.", .refused, retry: .no)
        case .notConnected:
            return .failure("\(record.displayName) is not connected in Yardlet. The user can connect it in Yardlet "
                + "Settings → Connectors; the same tool works again once they have.", .refused, retry: .no)
        }
        let tool = record.offeredTools.first { $0["name"]?.stringValue == toolName }
        if record.localService?.tools != nil, let schema = tool?["inputSchema"],
           let failure = AgentToolArgumentCheck.failure(tool: name, arguments: arguments, schema: schema) {
            return failure
        }
        let readOnly = tool?["annotations"]?["readOnlyHint"] == .bool(true)
        if record.localService?.usesWorkspaceMCP == true {
            guard let client = workspaceClient(for: record, tool: toolName), let address = record.account else {
                return .failure("Reconnect this Google Workspace account in Settings to use its tools.", .refused, retry: .no)
            }
            let session = accountSession(for: record)
            do {
                let message = record.localService == .gmail && toolName == "get_message"
                    ? try GmailWorkspaceMessage(arguments: arguments, taskID: context.taskID) : nil
                let token = try await session.accessToken()
                var result = try await client.callTool(name: toolName, arguments: message?.remoteArguments ?? arguments,
                                                       taskFolders: context.workspaceRoots,
                                                       accountAddress: address, token: token, refreshToken: { rejected in
                    try await session.refreshedAccessToken(replacing: rejected)
                }, responder: context.taskID.flatMap { googleWorkspaceResponder($0) })
                if let message {
                    result = try await message.result(result, api: GmailAPI(base: environment.google.gmailAPI, session: session))
                }
                return Self.toolResult(result, server: record.name)
            } catch OAuthAPISession.Failure.signInRequired {
                return googleSignInRequired(record)
            } catch {
                return .error(error.localizedDescription)
            }
        }
        let limit = environment.toolCallLimit
        let cachesView = caller == .model && context.taskID != nil && MCPAppTool.viewURI(of: tool) != nil
        let viewSession = cachesView ? session(for: record) : nil
        let answer = await Self.answer(within: limit) { [self] in
            await runConnectorTool(record, tool: toolName, arguments: arguments, readOnly: readOnly, context: context)
        }
        if let answer, let viewSession, sessions[record.id] === viewSession, let taskID = context.taskID {
            keepForView(answer, connector: record.id, task: taskID, tool: name, arguments: calledArguments)
        }
        guard let answer else {
            let seconds = Int(limit.components.seconds)
            if let client = stdioClients[record.id], await !client.initialized {
                let program = record.program.map { " (\($0.program))" } ?? ""
                return .failure("\(name) was not run: Yardlet waited \(seconds) seconds for \(record.name)'s program\(program) to "
                    + "start and answer its first message. A first start can take longer while the program is being downloaded. "
                    + "The call did not go out, so calling it again is safe.", .timedOut, retry: .later)
            }
            guard readOnly else {
                return .failure("\(record.name) did not answer within \(seconds) seconds, so Yardlet stopped waiting and "
                    + "cancelled the request. Whether \(name) took effect is unknown: check before calling it again.",
                    .outcomeUnknown, retry: .afterChecking)
            }
            return .failure("\(record.name) did not answer within \(seconds) seconds, so Yardlet stopped waiting. \(name) "
                + "changes nothing, so calling it again is safe.", .timedOut, retry: .later)
        }
        return answer
    }

    private func runConnectorTool(_ record: ConnectorRecord, tool toolName: String, arguments: ToolJSON, readOnly: Bool,
                                  context: ConnectorToolContext) async -> AgentToolResult {
        if record.program != nil { return await callProgramTool(record, tool: toolName, arguments: arguments) }
        switch record.localService {
        case let service? where service.isGoogle:
            return await callGoogleTool(record, tool: toolName, arguments: arguments)
        case let service? where service.isMicrosoft:
            return await callMicrosoftTool(record, tool: toolName, arguments: arguments, context: context)
        case .appStoreConnect?: return await callAppStoreConnectTool(record, tool: toolName, arguments: arguments)
        case .imapMail?:
            return await callMailAccountTool(record, tool: toolName, arguments: arguments, context: context)
        case .xcode?: return await callXcodeTool(record, tool: toolName, arguments: arguments)
        case let service?: return await callMacTool(record, service: service, tool: toolName, arguments: arguments)
        case nil: break
        }
        let session = session(for: record)
        var triedAgain = false
        while true {
            do {
                let result = try await session.callTool(name: toolName, arguments: arguments)
                credentialWasRead(record.id)
                return Self.toolResult(result, server: record.name)
            } catch ConnectorSession.Failure.signInRequired {
                update(record.id) { $0.status = .signInRequired }
                failures[record.id] = L10n.string("The server asked for a new sign-in.")
                return .failure("\(record.name) needs the user to sign in again: Yardlet Settings → Connectors → "
                    + "\(record.name).", .refused, retry: .no)
            } catch ConnectorSession.Failure.refreshUnavailable(let detail) {
                return .failure("Could not renew \(record.name)'s sign-in just now (\(detail)). The connection stays; "
                    + "try the call again shortly.", .unreachable, retry: .later)
            } catch ConnectorSession.Failure.credentialUnreadable(let detail) {
                let words = Self.unreadableCredential(detail)
                failures[record.id] = words
                unreadCredentials[record.id] = words
                return .failure("Yardlet could not read \(record.name)'s saved sign-in just now, so the call did not go out. "
                    + "The connection stays; try the call again shortly.", .unreachable, retry: .later)
            } catch MCPHTTPError.rpc(let code, let message) {
                guard code == MCPServer.ErrorCode.invalidParams else { return .error("\(record.name): \(message)") }
                return .failure("\(record.name) refused the arguments: \(message)", .invalidArguments, retry: .withChanges)
            } catch where readOnly && !triedAgain && !Task.isCancelled && Self.mayAskAgain(error) {
                triedAgain = true
                try? await environment.toolRetrySleep(.seconds(1))
            } catch {
                return Self.transportFailure(error, server: record.name, tool: toolName, readOnly: readOnly)
            }
        }
    }

    private static func mayAskAgain(_ error: Error) -> Bool {
        switch error {
        case let error as URLError:
            [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code)
        case MCPHTTPError.http(let status, _): [502, 503, 504].contains(status)
        default: false
        }
    }

    private static func transportFailure(_ error: Error, server: String, tool: String, readOnly: Bool) -> AgentToolResult {
        let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let unsent: Set<URLError.Code> = [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet,
                                          .secureConnectionFailed, .appTransportSecurityRequiresSecureConnection]
        if let error = error as? URLError, unsent.contains(error.code) {
            return .failure("Could not reach \(server): \(detail) The call did not go out; try it again shortly.",
                            .unreachable, retry: .later)
        }
        if case MCPHTTPError.sessionExpired = error {
            return .failure("\(server) ended its session twice, so the call did not run; try it again shortly.",
                            .unreachable, retry: .later)
        }
        if case MCPHTTPError.http(let status, _) = error, (400..<500).contains(status) {
            return .failure("\(server) refused the call: \(detail)", .refused,
                            retry: status == 429 ? .later : status == 403 ? .no : .withChanges)
        }
        guard readOnly else {
            return .failure("\(server) did not answer \(tool) (\(detail)), so whether it took effect is unknown: check "
                + "before calling it again.", .outcomeUnknown, retry: .afterChecking)
        }
        return .failure("\(server) did not answer \(tool) (\(detail)). It changes nothing, so calling it again is safe.",
                        .timedOut, retry: .later)
    }

    static func answer(within limit: Duration,
                       _ call: @escaping @MainActor () async -> AgentToolResult) async -> AgentToolResult? {
        let first = FirstAnswer()
        let work = Task { @MainActor in await first.give(await call()) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            await first.give(nil)
        }
        let answer = await first.value()
        work.cancel()
        timer.cancel()
        return answer
    }

    private actor FirstAnswer {
        private var answer: AgentToolResult??
        private var waiter: CheckedContinuation<AgentToolResult?, Never>?

        func give(_ value: AgentToolResult?) {
            guard answer == nil else { return }
            answer = .some(value)
            waiter?.resume(returning: value)
            waiter = nil
        }

        func value() async -> AgentToolResult? {
            if let answer { return answer }
            return await withCheckedContinuation { waiter = $0 }
        }
    }


    func searchConnectedContacts(matching query: String, limit: Int = 12) -> [MailAddress] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let store = environment.macData,
              connectors.contains(where: { $0.localService == .appleContacts && $0.status == .connected && isOn($0.id) }),
              store.access(.contacts) == .granted,
              let contacts = try? store.contacts(matching: trimmed, limit: limit) else { return [] }
        return contacts.flatMap { contact -> [MailAddress] in
            let full = [contact.givenName, contact.familyName].map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            let name = full.isEmpty ? contact.organization : full
            return contact.emails.compactMap { entry in
                let email = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard email.contains("@"), !email.contains(" ") else { return nil }
                return MailAddress(name: name, address: email)
            }
        }
    }

    func mailAccounts() -> [(MailAccount, any MailAccountTransport)] {
        connectors.compactMap { record in
            guard let address = record.account, let service = record.localService else { return nil }
            let tools = ConnectorToolNaming.accountToolPrefix(for: service, among: connectors)
            guard service == .gmail ? record.googleMailboxSignIn == true : record.status == .connected else {
                return signedOutMailAccount(record, service: service, address: address, tools: tools)
            }
            switch service {
            case .gmail:
                let account = MailAccount(id: record.credentialID, address: address, provider: .gmail, connectorSlug: tools)
                let api = GmailAPI(base: environment.google.gmailAPI, session: googleUISession(for: record, mailbox: true))
                return (account, GmailMailTransport(api: api, account: account))
            case .outlookMail:
                let account = MailAccount(id: record.credentialID, address: address, provider: .outlook, connectorSlug: tools)
                let api = GraphAPI(base: environment.microsoft.graph, session: accountSession(for: record))
                return (account, OutlookMailTransport(api: api, account: account))
            case .imapMail:
                guard let session = imapSession(record) else { return nil }
                let account = MailAccount(id: record.id, address: address, provider: .imap, connectorSlug: tools,
                                          service: record.name)
                return (account, IMAPMailTransport(session: session, account: account))
            default:
                return nil
            }
        }
    }

    private func signedOutMailAccount(_ record: ConnectorRecord, service: LocalConnectorService, address: String,
                                      tools: String?) -> (MailAccount, any MailAccountTransport)? {
        switch service {
        case .gmail:
            let hasOther = connectors.contains {
                $0.localService == .imapMail && $0.account?.caseInsensitiveCompare(address) == .orderedSame
            }
            guard record.googleMailboxSignInEnded == true, !hasOther else { return nil }
            return (MailAccount(id: record.credentialID, address: address, provider: .gmail, connectorSlug: tools, needsSignIn: true),
                    SignedOutMailTransport())
        case .outlookMail where record.needsItsSignInAgain:
            return (MailAccount(id: record.credentialID, address: address, provider: .outlook, connectorSlug: tools, needsSignIn: true),
                    SignedOutMailTransport())
        case .imapMail where record.needsItsSignInAgain:
            return (MailAccount(id: record.id, address: address, provider: .imap, connectorSlug: tools, service: record.name,
                                needsSignIn: true),
                    SignedOutMailTransport(message: L10n.string("The mail server refused the app password.")))
        default:
            return nil
        }
    }

    func signInGoogleCalendarUI(account requestedID: UUID? = nil) async throws {
        let key = requestedID ?? UUID()
        let signIn = Task { try await performGoogleCalendarSignIn(account: requestedID) }
        calendarSignIns[key] = signIn
        defer { if calendarSignIns[key] == signIn { calendarSignIns[key] = nil } }
        try await withTaskCancellationHandler {
            try await signIn.value
        } onCancel: { signIn.cancel() }
    }

    private func performGoogleCalendarSignIn(account requestedID: UUID?) async throws {
        guard googleBuiltInApp != nil else { throw GoogleSignInError.noApp }
        let id = requestedID ?? UUID()
        let original = requestedID.flatMap { account($0) }
        if requestedID != nil && original?.provider != .google { throw CancellationError() }
        defer { for record in accountRecords(id) { activity[record.id] = nil } }
        let grant = try await signIn(.google, account: id, address: original?.address,
                                     services: [.googleCalendar], calendarUI: true)
        let session = OAuthAPISession(id: id, credentials: InMemoryConnectorCredentialStore(), http: environment.http,
                                      now: environment.now)
        await session.use(grant)
        let identity = try await accountAddress(.google, session: session, granted: [.googleCalendar])
        if let address = original?.address, identity.caseInsensitiveCompare(address) != .orderedSame {
            throw ConnectorOAuthError.authorizationDenied(L10n.string("The service signed in to a different account. Reconnect and choose the original account."))
        }
        try Task.checkCancellation()
        if requestedID != nil && account(id) == nil { throw CancellationError() }
        let existing = original.flatMap { account($0.id) } ?? googleAccounts.first { $0.address?.lowercased() == identity.lowercased() }
        var row = existing?.record(.googleCalendar) ?? makeAccountRecord(.googleCalendar, address: identity, accountID: existing?.id)
        let target = existing?.id ?? row.id
        let newAccount = existing == nil
        if newAccount {
            row.googleAgentDisabled = true
            connectors.append(row)
        }
        let keepMailbox = existing?.services.contains { $0.googleMailboxSignIn == true } == true
        do {
            try await googleStore { credentials in
                try credentials.update(target) { value in
                    var combined = value ?? ConnectorCredential(kind: .client, accessToken: "")
                    if keepMailbox, combined.uiMailboxGrant == nil, combined.uiClientID != credentials.builtInClientID {
                        combined.uiMailboxGrant = GoogleMailboxGrant(combined.calendarGrant(endpoint: credentials.tokenEndpoint))
                    }
                    combined.setCalendarGrant(grant)
                    value = combined
                }
            }
        } catch {
            if newAccount, let current = account(target), current.services == [row] { remove(row.id) }
            throw error
        }
        guard let current = account(target) else { throw CancellationError() }
        calendarUISessions[target] = nil
        if current.record(.googleCalendar) == nil {
            row = makeAccountRecord(.googleCalendar, address: identity, accountID: target)
            row.googleAgentDisabled = true
            row.hasGoogleUISignIn = true
            connectors.append(row)
        }
        for record in accountRecords(target) {
            update(record.id) {
                $0.hasGoogleUISignIn = true
                $0.account = identity
            }
        }
    }

    private func googleUISession(for record: ConnectorRecord, mailbox: Bool = false) -> OAuthAPISession {
        let id = record.credentialID
        if let session = mailbox ? mailboxUISessions[id] : calendarUISessions[id] { return session }
        let session = OAuthAPISession(id: id, credentials: googleCredentials.sessionStore(mailbox ? .mailbox : .calendar),
                                      http: environment.http, now: environment.now) { [weak self] in
            await self?.googleUIGrantExpired(id)
        }
        if mailbox { mailboxUISessions[id] = session } else { calendarUISessions[id] = session }
        return session
    }

    private func googleUIGrantExpired(_ id: UUID) async {
        let previousCalendar = calendarUISessions[id]
        let previousMailbox = mailboxUISessions[id]
        guard let (calendar, mailbox) = try? await googleStore({ credentials in
            let calendar = try credentials.sessionStore(.calendar).load(id) != nil
            let mailbox = try credentials.sessionStore(.mailbox).load(id) != nil
            return (calendar, mailbox)
        }) else { return }
        for record in accountRecords(id) {
            update(record.id) {
                if !calendar, previousCalendar === calendarUISessions[id], $0.hasGoogleUISignIn {
                    $0.hasGoogleUISignIn = false
                    $0.googleUISignInEnded = true
                }
                if !mailbox, previousMailbox === mailboxUISessions[id], $0.googleMailboxSignIn == true {
                    $0.googleMailboxSignIn = false
                    $0.googleMailboxSignInEnded = true
                }
            }
        }
    }

    func calendarAccounts() -> [(CalendarAccount, any CalendarAccountTransport)] {
        connectors.compactMap { record in
            guard let service = record.localService else { return nil }
            guard service == .googleCalendar ? record.hasGoogleUISignIn : record.status == .connected else {
                guard let address = record.account,
                      service == .googleCalendar ? record.googleUISignInEnded == true
                        : service == .outlookCalendar && record.needsItsSignInAgain else { return nil }
                let account = CalendarAccount(id: record.credentialID, provider: service == .googleCalendar ? .google : .outlook,
                                              address: address,
                                              connectorSlug: ConnectorToolNaming.accountToolPrefix(for: service, among: connectors),
                                              needsSignIn: true)
                return (account, SignedOutCalendarTransport())
            }
            switch service {
            case .googleCalendar:
                guard let address = record.account else { return nil }
                let account = CalendarAccount(id: record.credentialID, provider: .google, address: address,
                                              connectorSlug: ConnectorToolNaming.accountToolPrefix(for: service, among: connectors))
                let api = GoogleCalendarAPI(rest: GoogleREST(base: environment.google.calendarAPI, session: googleUISession(for: record)))
                return (account, GoogleCalendarTransport(api: api, account: account, timeZone: environment.timeZone))
            case .outlookCalendar:
                guard let address = record.account else { return nil }
                let account = CalendarAccount(id: record.credentialID, provider: .outlook, address: address,
                                              connectorSlug: ConnectorToolNaming.accountToolPrefix(for: service, among: connectors))
                let api = OutlookCalendarAPI(graph: GraphAPI(base: environment.microsoft.graph, session: accountSession(for: record)))
                return (account, OutlookCalendarTransport(api: api, account: account, timeZone: environment.timeZone))
            case .appleCalendar:
                guard let store = environment.macData else { return nil }
                let account = CalendarAccount(id: record.id, provider: .apple, connectorSlug: record.slug)
                return (account, MacCalendarTransport(store: store, account: account))
            default:
                return nil
            }
        }
    }

    func mailDraftPreview(tool name: String, arguments: [String: ToolJSON]) async -> MailDraftPreview? {
        guard let (owner, _) = owner(ofTool: name) else { return nil }
        let account: ConnectorRecord? = switch owner {
        case .connector(let record): record
        case .accounts(_, let accounts):
            Self.record(forAccount: arguments[ConnectorToolNaming.accountArgument]?.stringValue, in: accounts)
        }
        guard let record = account, record.status == .connected else { return nil }
        switch record.localService {
        case .outlookMail?:
            let api = GraphAPI(base: environment.microsoft.graph, session: accountSession(for: record))
            return try? await OutlookMailToolRunner(api: api).draftPreview(arguments)
        case .imapMail?:
            return try? await mailAccountRunner(record)?.draftPreview(arguments)
        default:
            return nil
        }
    }

    private func owner(ofTool name: String) -> (ToolOwner, String)? {
        for owner in toolOwners(listedIn: nil) {
            let prefix: String, tools: [ToolJSON]
            switch owner {
            case .connector(let record): (prefix, tools) = (record.slug, record.offeredTools)
            case .accounts(let service, let records):
                (prefix, tools) = (ConnectorToolNaming.accountToolPrefix(for: service, among: connectors), sharedTools(service, records: records))
            }
            guard name.hasPrefix(prefix + "_") else { continue }
            for tool in tools {
                guard let original = tool["name"]?.stringValue else { continue }
                if ConnectorToolNaming.name(slug: prefix, tool: original) == name { return (owner, original) }
            }
        }
        return nil
    }

    private static func record(forAccount address: String?, in accounts: [ConnectorRecord]) -> ConnectorRecord? {
        guard let address = address?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else { return nil }
        return accounts.first { $0.account?.caseInsensitiveCompare(address) == .orderedSame }
    }

    static func exposedTool(_ tool: ToolJSON, of record: ConnectorRecord) -> ToolJSON? {
        guard var fields = tool.objectValue, let name = fields["name"]?.stringValue, MCPAppTool.isForModel(tool) else {
            return nil
        }
        MCPAppTool.removingViewMeta(from: &fields)
        fields["name"] = .string(ConnectorToolNaming.name(slug: record.slug, tool: name))
        let title = fields["title"]?.stringValue ?? fields["annotations"]?["title"]?.stringValue ?? name
        fields["title"] = .string("\(record.displayName): \(title)")
        fields["description"] = .string("[\(record.displayName)] \(fields["description"]?.stringValue ?? title)")
        if fields["inputSchema"]?.objectValue == nil {
            fields["inputSchema"] = .object(["type": .string("object")])
        }
        return .object(fields)
    }

    static func exposedTool(_ tool: ToolJSON, of service: LocalConnectorService, prefix: String,
                            accounts: [String]) -> ToolJSON? {
        guard var fields = tool.objectValue, let name = fields["name"]?.stringValue else { return nil }
        fields["name"] = .string(ConnectorToolNaming.name(slug: prefix, tool: name))
        let title = fields["title"]?.stringValue ?? fields["annotations"]?["title"]?.stringValue ?? name
        fields["title"] = .string("\(service.name): \(title)")
        fields["description"] = .string("[\(service.name)] \(fields["description"]?.stringValue ?? title)")
        fields["inputSchema"] = accountInput(fields["inputSchema"], of: service, accounts: accounts)
        return .object(fields)
    }

    static func accountInput(_ input: ToolJSON?, of service: LocalConnectorService, accounts: [String]) -> ToolJSON {
        var schema = input?.objectValue ?? ["type": .string("object")]
        var properties = schema["properties"]?.objectValue ?? [:]
        let argument = ConnectorToolNaming.accountArgument
        properties[argument] = .object([
            "type": .string("string"),
            "enum": .array(accounts.map(ToolJSON.string)),
            "description": .string("The \(service.name) account this call acts in, by its address.")
        ])
        schema["properties"] = .object(properties)
        let required = (schema["required"]?.arrayValue ?? []).filter { $0.stringValue != argument }
        schema["required"] = .array([.string(argument)] + required)
        return .object(schema)
    }

    static func toolResult(_ result: ToolJSON, server: String) -> AgentToolResult {
        let answer = AgentToolResult(
            content: (result["content"]?.arrayValue ?? []).map { .json($0) },
            isError: result["isError"] == .bool(true),
            structuredContent: result["structuredContent"]
        )
        guard answer.isError, answer.structuredContent == nil,
              answer.text.contains("Invalid arguments for tool ") || answer.text.contains(" validation error for ")
        else { return answer }
        return .failure("\(server) refused the arguments: \(argumentIssues(in: answer.text) ?? answer.text)",
                        .invalidArguments, retry: .withChanges)
    }

    private static func argumentIssues(in text: String) -> String? {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let issues = try? JSONDecoder().decode([ToolJSON].self, from: Data(text[start...end].utf8)),
              !issues.isEmpty else { return nil }
        let lines = issues.compactMap { issue -> String? in
            guard let message = issue["message"]?.stringValue else { return nil }
            let path = (issue["path"]?.arrayValue ?? []).map { part -> String in
                if case .integer(let index) = part { return "[\(index)]" }
                return part.stringValue ?? ""
            }.joined(separator: ".").replacingOccurrences(of: ".[", with: "[")
            let expected = issue["expected"]?.stringValue.map { " (expected \($0))" } ?? ""
            return (path.isEmpty ? "" : path + ": ") + message + expected
        }
        guard !lines.isEmpty else { return nil }
        let lead = text[..<start].trimmingCharacters(in: .whitespacesAndNewlines)
        return (lead.isEmpty ? "" : lead + " ") + lines.joined(separator: "; ")
    }

    private func refreshWorkspaceTools(_ record: ConnectorRecord) async {
        guard let service = record.localService, service.usesWorkspaceMCP else { return }
        let session = accountSession(for: record)
        do {
            let listings = try await GoogleWorkspaceEndpoint.discover(service.workspaceEndpoints, session: session,
                                                                       transport: environment.googleWorkspaceTransport)
            guard !Task.isCancelled, self.record(record.id)?.status == .connected,
                  accountSessions[record.credentialID] === session else { return }
            var tools: [ToolJSON] = []
            var routes: [String: GoogleWorkspaceEndpoint] = [:]
            var warnings: [String] = []
            var successful = false
            for listing in listings {
                let definitions: [ToolJSON]
                switch listing.result {
                case .success(let discovered):
                    successful = true
                    definitions = discovered
                case .failure(let error):
                    if case OAuthAPISession.Failure.signInRequired = error { throw error }
                    warnings.append("\(listing.endpoint.url.host() ?? listing.endpoint.rawValue): \(error.localizedDescription)")
                    definitions = GoogleWorkspaceEndpoint.mayUseCachedTools(after: error) ? record.tools.filter { tool in
                        tool["name"]?.stringValue.flatMap { record.workspaceToolEndpoints?[$0] } == listing.endpoint
                    } : []
                }
                for tool in definitions {
                    guard let name = tool["name"]?.stringValue, routes[name] == nil else { continue }
                    routes[name] = listing.endpoint
                    tools.append(tool)
                }
            }
            failures[record.id] = warnings.isEmpty ? nil : warnings.joined(separator: "\n")
            update(record.id) {
                $0.tools = tools
                $0.workspaceToolEndpoints = routes
                if successful { $0.toolsUpdatedAt = environment.now() }
                if !successful && tools.isEmpty { $0.status = .notConnected }
            }
        } catch {
            guard !Task.isCancelled, self.record(record.id)?.status == .connected,
                  accountSessions[record.credentialID] === session else { return }
            if case OAuthAPISession.Failure.signInRequired = error { _ = googleSignInRequired(record) }
            failures[record.id] = error.localizedDescription
        }
    }

    private func refreshToolsIfStale(_ record: ConnectorRecord) {
        let age = record.toolsUpdatedAt.map { environment.now().timeIntervalSince($0) } ?? .infinity
        let workspace = record.localService?.usesWorkspaceMCP == true
        guard age > environment.toolListMaximumAge || record.needsWorkspaceToolDiscovery,
              toolRefreshes[record.id] == nil, connectTasks[taskKey(record.id)] == nil else { return }
        if workspace {
            toolRefreshes[record.id] = Task {
                await refreshWorkspaceTools(record)
                if !Task.isCancelled { toolRefreshes[record.id] = nil }
            }
            return
        }
        let session = session(for: record)
        toolRefreshes[record.id] = Task { [weak self] in
            let tools = try? await session.listTools()
            let icons = await session.serverIcons()
            guard let self, !Task.isCancelled else { return }
            self.toolRefreshes[record.id] = nil
            guard let tools else { return }
            self.credentialWasRead(record.id)
            self.update(record.id) {
                $0.tools = tools
                $0.toolsUpdatedAt = self.environment.now()
                $0.serverIcons = icons.isEmpty ? nil : icons
            }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        switch error {
        case is CancellationError, ConnectorOAuthError.declined, GitHubDeviceSignIn.Failure.denied: true
        default: false
        }
    }

    private func saveCredential(_ credential: ConnectorCredential, for id: UUID, at destination: String) async throws {
        try Task.checkCancellation()
        let wasSavedConnector = record(id) != nil
        let credentials = environment.credentials
        let saved = credential.bound(to: destination)
        let write = Task.detached {
            try Task.checkCancellation()
            let previous = try credentials.load(id)
            try Task.checkCancellation()
            try credentials.save(saved, for: id)
            return previous
        }
        let previous = try await withTaskCancellationHandler {
            try await write.value
        } onCancel: { write.cancel() }
        guard !Task.isCancelled else {
            let restored = wasSavedConnector && record(id) == nil ? nil : previous
            try? await Task.detached {
                guard try credentials.load(id) == saved else { return }
                if let restored { try credentials.save(restored, for: id) }
                else { try credentials.delete(id) }
            }.value
            throw CancellationError()
        }
    }

    private func store<T: Sendable>(_ operation: @escaping @Sendable (any ConnectorCredentialStoring) throws -> T) async throws -> T {
        let credentials = environment.credentials
        return try await Task.detached { try operation(credentials) }.value
    }

    private func googleStore<T: Sendable>(
        _ operation: @escaping @Sendable (GoogleAccountCredentials) throws -> T
    ) async throws -> T {
        let credentials = googleCredentials
        let change = Task.detached { [previous = pendingCredentialChange] in
            await previous?.value
            try Task.checkCancellation()
            return try operation(credentials)
        }
        pendingCredentialChange = Task { _ = await change.result }
        return try await withTaskCancellationHandler {
            try await change.value
        } onCancel: { change.cancel() }
    }

    private func store<T: Sendable>(
        at destination: String,
        _ operation: @escaping @Sendable (any ConnectorCredentialStoring) throws -> T
    ) async throws -> T {
        let credentials = environment.credentials.bound(to: destination)
        return try await Task.detached { try operation(credentials) }.value
    }

    private func forgetCredential(_ id: UUID, keepingClient: Bool) {
        let credentials = environment.credentials
        let google = accountRecords(id).contains(where: \.isGoogle) ? googleCredentials : nil
        let keeps = keepingClient && (record(id)?.usesRegisteredClient == true || record(id)?.program != nil)
        pendingCredentialChange = Task.detached { [previous = pendingCredentialChange] in
            await previous?.value
            if let google {
                try? google.update(id) { value in
                    if keepingClient { value?.clearAgentGrant() } else { value = nil }
                }
            } else if keeps, let client = (try? credentials.load(id))??.keptAfterDisconnect {
                try? credentials.save(client, for: id)
            } else {
                try? credentials.delete(id)
            }
        }
    }

    func waitForPendingDeletions() async {
        await pendingCredentialChange?.value
    }

    private func session(for record: ConnectorRecord) -> ConnectorSession {
        if let session = sessions[record.id], session.endpoint == record.serverURL { return session }
        let session = ConnectorSession(
            id: record.id,
            endpoint: record.serverURL,
            tokenQueryParameter: record.tokenQueryParameter,
            tokenHeader: record.tokenHeader,
            needsCredential: record.authorization != .none,
            credentials: environment.credentials.bound(to: record.credentialDestination),
            http: environment.http,
            clientVersion: environment.clientVersion,
            now: environment.now,
            sleep: environment.refreshRetrySleep
        )
        sessions[record.id] = session
        return session
    }

    private func update(_ id: UUID, _ change: (inout ConnectorRecord) -> Void) {
        guard let index = connectors.firstIndex(where: { $0.id == id }) else { return }
        var record = connectors[index]
        change(&record)
        if record != connectors[index] { connectors[index] = record }
    }

    private static func unreadableCredential(_ detail: String) -> String {
        L10n.format("Yardlet could not read the saved sign-in or access token: %@", detail)
    }

    private func credentialWasRead(_ id: UUID) {
        guard let words = unreadCredentials.removeValue(forKey: id), failures[id] == words else { return }
        failures[id] = nil
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private func message(for error: Error, connector record: ConnectorRecord) -> String {
        if ConnectorSignInContext.userAgent != nil {
            return L10n.string("The service could not be connected. Check its setup and try again.")
        }
        return switch error {
        case ConnectorSession.Failure.signInRequired:
            record.authorization == .token
                ? L10n.string("The server did not accept the access token.")
                : L10n.string("The server asked for a new sign-in.")
        case ConnectorSession.Failure.refreshUnavailable(let detail):
            L10n.format("The sign-in could not be renewed just now: %@", detail)
        case ConnectorSession.Failure.credentialUnreadable(let detail):
            Self.unreadableCredential(detail)
        case let error as LocalizedError:
            error.errorDescription ?? String(describing: error)
        default:
            error.localizedDescription
        }
    }
}

enum MCPAppViewFailure: Error, Equatable {
    case noView
    case notConnected(String)
    case timedOut
    case refused(String)
}

extension ConnectorCenter {
    var clientVersion: String { environment.clientVersion }

    static let keptViews = 8
    static let viewReadLimit: Duration = .seconds(30)
    static let largestKeptResult = 1024 * 1024

    private func viewOwner(ofTool name: String) -> (record: ConnectorRecord, tool: ToolJSON, uri: String)? {
        guard let (owner, toolName) = owner(ofTool: name), case .connector(let record) = owner,
              record.localService == nil,
              let tool = record.offeredTools.first(where: { $0["name"]?.stringValue == toolName }),
              let uri = MCPAppTool.viewURI(of: tool) else { return nil }
        return (record, tool, uri)
    }

    fileprivate func keepForView(_ answer: AgentToolResult, connector: UUID, task: UUID, tool: String, arguments: ToolJSON) {
        let result = answer.callToolResult
        guard let size = try? JSONEncoder().encode(result).count, size <= Self.largestKeptResult else { return }
        appCalls.record(result, connector: connector, task: task, tool: tool, arguments: arguments)
    }

    func appView(forTool name: String) async throws -> (view: MCPAppView, tool: ToolJSON) {
        guard let owner = viewOwner(ofTool: name) else { throw MCPAppViewFailure.noView }
        guard owner.record.status == .connected else { throw MCPAppViewFailure.notConnected(owner.record.name) }
        let key = owner.record.id.uuidString + " " + owner.uri
        if let index = appViews.firstIndex(where: { $0.key == key }) {
            let kept = appViews.remove(at: index)
            appViews.append(kept)
            return (kept.view, owner.tool)
        }
        let result = try await readResource(owner.record, uri: owner.uri)
        let view = try MCPAppView.read(result, uri: owner.uri)
        appViews.removeAll { $0.key == key }
        appViews.append((key, view))
        if appViews.count > Self.keptViews { appViews.removeFirst(appViews.count - Self.keptViews) }
        return (view, owner.tool)
    }

    func readFromView(viewTool: String, uri: String) async throws -> ToolJSON {
        guard let owner = viewOwner(ofTool: viewTool) else { throw MCPAppViewFailure.noView }
        guard uri.lowercased().hasPrefix("ui://") else {
            throw MCPAppViewFailure.refused("A view may read only ui:// resources of its own connector.")
        }
        guard owner.record.status == .connected else { throw MCPAppViewFailure.notConnected(owner.record.name) }
        return try await readResource(owner.record, uri: uri)
    }

    func callFromView(viewTool: String, tool toolName: String, arguments: ToolJSON, context: ConnectorToolContext,
                      ask: @MainActor (_ connector: String, _ tool: String, _ arguments: ToolJSON) async -> Bool)
        async throws -> ToolJSON {
        guard let owner = viewOwner(ofTool: viewTool) else { throw MCPAppViewFailure.noView }
        guard let tool = owner.record.offeredTools.first(where: { $0["name"]?.stringValue == toolName }),
              MCPAppTool.isForViews(tool) else {
            throw MCPAppViewFailure.refused("\(owner.record.name) has no tool \(toolName) its views may call.")
        }
        if tool["annotations"]?["readOnlyHint"] != .bool(true),
           !(await ask(owner.record.displayName, toolName, arguments)) {
            throw MCPAppViewFailure.refused("The person did not allow \(toolName).")
        }
        let name = ConnectorToolNaming.name(slug: owner.record.slug, tool: toolName)
        guard let answer = await callConnectorTool(named: name, arguments: arguments, for: context, caller: .view) else {
            throw MCPAppViewFailure.noView
        }
        return answer.callToolResult
    }

    private func readResource(_ record: ConnectorRecord, uri: String) async throws -> ToolJSON {
        let read: @Sendable () async throws -> ToolJSON
        if record.program != nil {
            let client = try await programClient(record)
            read = { try await client.readResource(uri: uri) }
        } else {
            let session = session(for: record)
            read = { try await session.readResource(uri: uri) }
        }
        return try await withThrowingTaskGroup(of: ToolJSON.self) { group in
            group.addTask { try await read() }
            group.addTask {
                try await Task.sleep(for: Self.viewReadLimit)
                throw MCPAppViewFailure.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw MCPAppViewFailure.timedOut }
            return first
        }
    }
}

actor ConnectorSession {
    enum Failure: Error {
        case signInRequired(BearerChallenge?)
        case refreshUnavailable(String)
        case credentialUnreadable(String)
    }

    private enum Refresh: Sendable {
        case refreshed
        case refused
        case unavailable(String)

        var isRefreshed: Bool {
            if case .refreshed = self { true } else { false }
        }
    }

    static let refreshRetryDelays: [Duration] = [.seconds(1), .seconds(2)]

    nonisolated let endpoint: URL
    private let id: UUID
    private let tokenQueryParameter: String?
    private let tokenHeader: String?
    private let needsCredential: Bool
    private let client: MCPHTTPClient
    private let credentials: any ConnectorCredentialStoring
    private let http: any ConnectorHTTPTransport
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private var credential: ConnectorCredential?
    private var loaded = false
    private var refreshing: Task<Refresh, Never>?

    init(
        id: UUID,
        endpoint: URL,
        tokenQueryParameter: String? = nil,
        tokenHeader: String? = nil,
        needsCredential: Bool = true,
        credentials: any ConnectorCredentialStoring,
        http: any ConnectorHTTPTransport,
        clientVersion: String,
        now: @escaping @Sendable () -> Date,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.id = id
        self.endpoint = endpoint
        self.tokenQueryParameter = tokenQueryParameter
        self.tokenHeader = tokenHeader
        self.needsCredential = needsCredential
        self.credentials = credentials
        self.http = http
        self.now = now
        self.sleep = sleep
        client = MCPHTTPClient(endpoint: endpoint, transport: http, clientVersion: clientVersion)
    }

    func use(_ credential: ConnectorCredential?) async {
        self.credential = credential
        loaded = true
        await client.reset()
        await present(credential)
    }

    private func present(_ credential: ConnectorCredential?) async {
        if let tokenQueryParameter {
            await client.setQueryToken(name: tokenQueryParameter, value: credential?.presentedToken)
        } else if let tokenHeader {
            await client.setHeaderToken(name: tokenHeader, value: credential?.presentedToken)
        } else {
            await client.setBearer(credential?.presentedToken)
        }
    }

    func listTools() async throws -> [ToolJSON] {
        try await authorized { try await $0.listTools() }
    }

    func serverIcons() async -> [MCPServerIcon] {
        await client.serverIcons
    }

    func callTool(name: String, arguments: ToolJSON) async throws -> ToolJSON {
        try await authorized { try await $0.callTool(name: name, arguments: arguments) }
    }

    func readResource(uri: String) async throws -> ToolJSON {
        try await authorized { try await $0.readResource(uri: uri) }
    }

    private func authorized<T: Sendable>(_ operation: @Sendable (MCPHTTPClient) async throws -> T) async throws -> T {
        if !loaded {
            do {
                credential = try credentials.load(id)
                loaded = true
            } catch {
                guard !needsCredential else { throw Failure.credentialUnreadable(Self.describe(error)) }
            }
            await present(credential)
        }
        var early: Refresh?
        if let current = credential, current.kind == .oauth, current.needsRefresh(at: now()) {
            early = try await refresh(from: current.accessToken)
        }
        let tokenUsed = credential?.accessToken
        do {
            return try await operation(client)
        } catch MCPHTTPError.unauthorized(let challenge) {
            let outcome: Refresh
            if let early, !early.isRefreshed { outcome = early } else { outcome = try await refresh(from: tokenUsed) }
            switch outcome {
            case .refreshed: break
            case .refused: throw Failure.signInRequired(challenge)
            case .unavailable(let detail): throw Failure.refreshUnavailable(detail)
            }
            do {
                return try await operation(client)
            } catch MCPHTTPError.unauthorized(let challenge) {
                throw Failure.signInRequired(challenge)
            }
        }
    }

    private func refresh(from staleToken: String?) async throws -> Refresh {
        if let current = credential?.accessToken, current != staleToken { return .refreshed }
        let task = refreshing ?? Task {
            defer { refreshing = nil }
            return await renew()
        }
        refreshing = task
        return try await task.valueUnlessCancelled()
    }

    private func renew() async -> Refresh {
        if await adoptStoredReplacement(), let current = credential, !current.needsRefresh(at: now()) {
            return .refreshed
        }
        var failure = ""
        for attempt in 0...Self.refreshRetryDelays.count {
            guard let current = credential, current.kind == .oauth, current.refreshToken != nil else { return .refused }
            do {
                let refreshed = try await ConnectorOAuth.refresh(current, http: http, now: now())
                guard credential == current else { return .refreshed }
                switch Result(catching: { try credentials.load(id) }) {
                case .success(let stored?) where stored.refreshToken != current.refreshToken: break
                case .success(nil): break
                default: try? credentials.save(refreshed, for: id)
                }
                credential = refreshed
                await present(refreshed)
                return .refreshed
            } catch let error where Self.isRefusal(error) {
                if await adoptStoredReplacement() { return .refreshed }
                try? await sleep(Self.refreshRetryDelays[0])
                let hasReplacement = await adoptStoredReplacement()
                return hasReplacement || credential != current ? .refreshed : .refused
            } catch {
                failure = Self.describe(error)
                if attempt < Self.refreshRetryDelays.count {
                    try? await sleep(Self.refreshRetryDelays[attempt])
                }
            }
        }
        return .unavailable(failure)
    }

    private func adoptStoredReplacement() async -> Bool {
        guard let stored = try? credentials.load(id), stored.kind == .oauth, !stored.accessToken.isEmpty,
              stored.accessToken != credential?.accessToken || stored.refreshToken != credential?.refreshToken
        else { return false }
        if let storedExpiry = stored.expiresAt, let heldExpiry = credential?.expiresAt, storedExpiry < heldExpiry {
            return false
        }
        credential = stored
        await present(stored)
        return true
    }

    private static func isRefusal(_ error: Error) -> Bool {
        switch error {
        case ConnectorOAuthError.invalidGrant, ConnectorOAuthError.tokenRequestFailed: true
        default: false
        }
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
