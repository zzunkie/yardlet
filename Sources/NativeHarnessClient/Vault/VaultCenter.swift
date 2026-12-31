import Foundation
import YardletAgentTools

protocol VaultSecretStoring: Sendable {
    func load(_ id: UUID) throws -> VaultSecret?
    func save(_ secret: VaultSecret, for id: UUID) throws
    func delete(_ id: UUID) throws
    func deleteAll() throws
    func deleteAll(keeping wallet: VaultWallet?) throws
    func loadWallet() throws -> VaultWallet?
    func saveWallet(_ wallet: VaultWallet?) throws
    func loadShowsCredentials() throws -> Bool
    func saveShowsCredentials(_ shows: Bool) throws
    func unlock() throws
}

extension VaultSecretStoring {
    func unlock() throws {}
}

extension VaultSecretStoring {
    func deleteAll(keeping wallet: VaultWallet?) throws {
        try deleteAll()
        try saveWallet(wallet)
    }
}

final class InMemoryVaultSecretStore: VaultSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [UUID: VaultSecret]
    private var wallet: VaultWallet?
    private var showsCredentials = false

    init(_ secrets: [UUID: VaultSecret] = [:], wallet: VaultWallet? = nil) {
        self.secrets = secrets
        self.wallet = wallet
    }

    func load(_ id: UUID) throws -> VaultSecret? { lock.withLock { secrets[id] } }
    func save(_ secret: VaultSecret, for id: UUID) throws { lock.withLock { secrets[id] = secret } }
    func delete(_ id: UUID) throws { lock.withLock { secrets[id] = nil } }
    func deleteAll() throws {
        lock.withLock {
            secrets = [:]
            wallet = nil
        }
    }
    func loadWallet() throws -> VaultWallet? { lock.withLock { wallet } }
    func saveWallet(_ wallet: VaultWallet?) throws { lock.withLock { self.wallet = wallet } }
    func loadShowsCredentials() throws -> Bool { lock.withLock { showsCredentials } }
    func saveShowsCredentials(_ shows: Bool) throws { lock.withLock { showsCredentials = shows } }
}

struct VaultUse: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable { case filled, refused, saved, deleted }
    enum Confirmation: String, Codable, Sendable { case always, unlocked, touchID, person }

    var at: Date
    var taskID: UUID?
    var taskTitle: String?
    var harness: String?
    var itemID: UUID?
    var itemName: String?
    var origin: String
    var kinds: [String]
    var outcome: Outcome
    var reason: String?
    var confirmedBy: Confirmation?
}

protocol VaultRepository {
    func loadItems() -> [VaultItem]
    func saveItems(_ items: [VaultItem])
    func appendUse(_ use: VaultUse)
    func uses(of itemID: UUID, limit: Int) -> [VaultUse]
    func allUses() -> [VaultUse]
    func removeAll()
    var isUnread: Bool { get }
    @MainActor func waitUntilReadable() async
}

extension VaultRepository {
    var isUnread: Bool { false }
    @MainActor func waitUntilReadable() async {}
}

final class FileVaultRepository: VaultRepository {
    let directory: URL
    private let keepUses: TimeInterval
    private let encodeUses: @Sendable ([VaultUse]) throws -> Data
    private var history: [VaultUse]
    private(set) var isUnread = false

    struct Snapshot: Sendable {
        let items: [VaultItem]?
        let uses: [VaultUse]
    }

    init(directory: URL, keepUses: TimeInterval = 90 * 24 * 60 * 60, uses: [VaultUse]? = nil,
         encodeUses: @escaping @Sendable ([VaultUse]) throws -> Data = FileVaultRepository.encodeHistory) {
        self.directory = directory
        self.keepUses = keepUses
        self.encodeUses = encodeUses
        history = uses ?? Self.readUses(from: directory.appending(path: "usage.jsonl"))
    }

    static func live(homeURL: URL = FileManager.default.homeDirectoryForCurrentUser, uses: [VaultUse]? = nil) -> FileVaultRepository {
        FileVaultRepository(directory: homeURL
            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
            .appending(path: "vault", directoryHint: .isDirectory), uses: uses)
    }

    func loadSnapshot() -> Snapshot {
        let items = loadItems()
        return Snapshot(items: isUnread ? nil : items, uses: allUses())
    }

    private var itemsURL: URL { directory.appending(path: "items.json") }
    private var usesURL: URL { directory.appending(path: "usage.jsonl") }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func loadItems() -> [VaultItem] {
        do {
            let items = try StateFile.readUnlessHeld(itemsURL) {
                StateFile.entries(try Self.decoder.decode(SavedEntries<VaultItem>.self, from: $0), of: itemsURL)
            }
            isUnread = false
            return items ?? []
        } catch {
            isUnread = true
            return []
        }
    }

    @MainActor func waitUntilReadable() async { await StateFile.waitUntilReadable(itemsURL) }

    func saveItems(_ items: [VaultItem]) {
        guard !isUnread else { return StateFile.report(itemsURL, saved: false) }
        StateFile.save(itemsURL, isPrivate: true) { try Self.encoder.encode(items) }
    }

    func appendUse(_ use: VaultUse) {
        history.append(use)
        let cutoff = use.at.addingTimeInterval(-keepUses)
        history.removeAll { $0.at < cutoff }
        StateFile.save(usesURL, isPrivate: true) { [history, encodeUses] in try encodeUses(history) }
    }

    static func encodeHistory(_ history: [VaultUse]) throws -> Data {
        var data = Data()
        for use in history {
            data.append(try encoder.encode(use))
            data.append(0x0a)
        }
        return data
    }

    private static func readUses(from usesURL: URL) -> [VaultUse] {
        StateFileWriter.shared.flush()
        guard let text = (try? StateFile.data(usesURL)).map({ String(decoding: $0, as: UTF8.self) }) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { try? Self.decoder.decode(VaultUse.self, from: Data($0.utf8)) }
    }

    func uses(of itemID: UUID, limit: Int) -> [VaultUse] {
        return Array(history.filter { $0.itemID == itemID }.suffix(limit).reversed())
    }

    func allUses() -> [VaultUse] {
        return history
    }

    func removeAll() {
        let itemsURL = itemsURL
        StateFile.settle(itemsURL)
        StateFile.save(itemsURL) {
            for copy in StateFile.copiesAside(of: itemsURL) { try StateFile.remove(copy) }
            return nil
        }
        history = []
        StateFile.save(usesURL, isPrivate: true) { nil }
    }
}

final class InMemoryVaultRepository: VaultRepository {
    private(set) var items: [VaultItem]
    private(set) var uses: [VaultUse] = []

    init(items: [VaultItem] = []) {
        self.items = items
    }

    func loadItems() -> [VaultItem] { items }
    func saveItems(_ items: [VaultItem]) { self.items = items }
    func appendUse(_ use: VaultUse) { uses.append(use) }
    func uses(of itemID: UUID, limit: Int) -> [VaultUse] { Array(uses.filter { $0.itemID == itemID }.suffix(limit).reversed()) }
    func allUses() -> [VaultUse] { uses }
    func removeAll() {
        items = []
        uses = []
    }
}

enum VaultFillKind: String, Sendable {
    case login
    case oneTimeCode = "one_time_code"
    case passkey
    case newPassword = "new_password"
}

enum VaultPickerKind: Sendable {
    case signIn
    case code
}

extension VaultItem {
    func offers(_ kind: VaultPickerKind?) -> Bool {
        switch kind {
        case .signIn: hasPassword || hasPasskey
        case .code: hasOneTimeCode
        case nil: true
        }
    }

    var hasPasskeyBesidePassword: Bool { hasPassword && hasPasskey }
}

private extension VaultItem {
    func has(_ kind: VaultFillKind) -> Bool {
        switch kind {
        case .login: hasPassword
        case .oneTimeCode: hasOneTimeCode
        case .passkey: hasPasskey
        case .newPassword: false
        }
    }

    func isSameAccount(as other: VaultItem) -> Bool {
        !username.isEmpty && username.compare(other.username, options: .caseInsensitive) == .orderedSame
    }
}

struct VaultFillRequest: Sendable {
    var sessionID: UUID
    var itemName: String?
    var kind: VaultFillKind
    var origin: String
    var framedBy: [String] = []
    var afterAgentScript = false
    var pageAccounts = VaultPageAccounts()
    var itemID: UUID?
}

struct VaultPageAccounts: Sendable {
    var fieldValues: [String] = []
    var text = ""
}

struct VaultFillGrant {
    var item: VaultItem
    var username: String?
    var password: String?
    var secretFields: [VaultFormField]?
    var code: String?
    var codeSites: [String]?
    var passkey: VaultPasskey?
    var confirmedBy: VaultUse.Confirmation
    var chosen: (reason: String, among: Int)?
}

struct VaultRefusal: Error, Equatable {
    var message: String
    var failure = AgentToolFailure(.refused, retry: .no)

    static var changedElsewhere: VaultRefusal {
        VaultRefusal(message: L10n.string("This item changed elsewhere while it was open. Close it and open it again."))
    }
}

struct VaultChangedOutside: Error {}

struct VaultUnnamedUpdate: Equatable {
    var item: VaultItem?
    var holdsIt: Bool
    var choices: [VaultItem]
}

@MainActor
final class VaultCenter: ObservableObject {
    struct Environment {
        var secrets: any VaultSecretStoring
        var repository: any VaultRepository
        var suffixes: @Sendable () -> PublicSuffixList = { .bundled }
        var hmac: OneTimeCode.HMAC
        var isAllowedBuild: Bool
        var checkBuild: (@Sendable () async -> Bool)?
        var confirm: @MainActor (_ reason: String) async -> Bool = { _ in false }
        var randomBytes: VaultPasswordGenerator.RandomBytes = VaultPasswordGenerator.systemRandomBytes
        var now: () -> Date = Date.init
        var defaults: UserDefaults = .yardlet
        var isClosed: @Sendable () -> Bool = { false }
        var cannotAsk: @MainActor () -> Bool = { false }
        var holdsWallet: @Sendable () -> Bool = { false }
        var holdsSignIns: @Sendable () -> Bool = { false }
        var writeFile: @Sendable (Data, URL) throws -> Void = { try StateFile.write($0, to: $1, isPrivate: true) }
    }

    static let enabledKey = "Yardlet.vault.enabled"
    static let walletEnabledKey = "Yardlet.vault.wallet.enabled"
    static let didChangeNotification = Notification.Name("Yardlet.VaultCenter.didChange")
    static let itemsDidChangeNotification = Notification.Name("Yardlet.VaultCenter.itemsDidChange")

    private var visibilityRequest: UUID?
    private var lockGeneration = UUID()
    private var preparation: Task<Void, Never>?
    private let secretQueue = DispatchQueue(label: "Yardlet.vault.secrets", qos: .userInitiated)
    private var changingSecrets = false
    private var waitingChanges: [CheckedContinuation<Void, Never>] = []

    func beginChange() async {
        if changingSecrets {
            await withCheckedContinuation { waitingChanges.append($0) }
        } else {
            changingSecrets = true
        }
    }

    func endChange() {
        if waitingChanges.isEmpty { changingSecrets = false }
        else { waitingChanges.removeFirst().resume() }
    }

    private func store<T: Sendable>(_ operation: @escaping @Sendable (any VaultSecretStoring) throws -> T) async throws -> T {
        let secrets = environment.secrets
        return try await withCheckedThrowingContinuation { continuation in
            secretQueue.async {
                continuation.resume(with: Result { try operation(secrets) })
            }
        }
    }

    private var environment: Environment
    @Published private(set) var items: [VaultItem] {
        didSet { NotificationCenter.default.post(name: Self.itemsDidChangeNotification, object: self) }
    }
    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            environment.defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { lock(); onTurnedOff?() }
            onToolsChanged?()
            NotificationCenter.default.post(name: Self.itemsDidChangeNotification, object: self)
        }
    }
    @Published var isWalletEnabled: Bool {
        didSet {
            guard isWalletEnabled != oldValue else { return }
            environment.defaults.set(isWalletEnabled, forKey: Self.walletEnabledKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }
    private var storedWallet: VaultWallet?
    @Published private(set) var hidesCredentials: Bool
    private(set) var isUnlocked = false
    var describeTask: @MainActor (UUID) -> (title: String, harness: String)? = { _ in nil }
    var notify: @MainActor (_ title: String, _ body: String, _ taskID: UUID?) -> Void = { _, _, _ in }
    var onToolsChanged: (() -> Void)?
    var onTurnedOff: (() -> Void)?

    init(environment: Environment, savedItems: [VaultItem]? = nil) {
        self.environment = environment
        items = savedItems ?? environment.repository.loadItems()
        isEnabled = environment.defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        isWalletEnabled = environment.defaults.object(forKey: Self.walletEnabledKey) as? Bool ?? true
        hidesCredentials = true
        if environment.repository.isUnread { takeSavedLater() }
    }

    private func takeSavedLater() {
        let repository = environment.repository
        Task { [weak self] in
            while repository.isUnread {
                await repository.waitUntilReadable()
                guard let self else { return }
                self.takeSaved()
            }
        }
    }

    private func takeSaved() {
        let saved = environment.repository.loadItems()
        guard !environment.repository.isUnread else { return }
        let known = Set(items.map(\.id)), hasAdded = !items.isEmpty
        items = saved.filter { !known.contains($0.id) } + items
        if hasAdded { environment.repository.saveItems(items) }
        onToolsChanged?()
    }

    func prepare() async {
        if let preparation { await preparation.value; return }
        let task = Task { @MainActor in
            let allowed = await environment.checkBuild?() ?? environment.isAllowedBuild
            let shows = allowed ? (try? await store { try $0.loadShowsCredentials() }) == true : false
            let availabilityChanged = environment.isAllowedBuild != allowed
            if availabilityChanged { objectWillChange.send() }
            environment.isAllowedBuild = allowed
            if visibilityRequest == nil || !shows { hidesCredentials = !shows }
            if availabilityChanged { onToolsChanged?() }
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
        preparation = task
        await task.value
    }

    func checkAgain() async {
        guard !environment.isAllowedBuild, let last = preparation else { return }
        await last.value
        if !environment.isAllowedBuild, preparation == last { preparation = nil }
        await prepare()
    }

    var isClosed: Bool { environment.isAllowedBuild && environment.isClosed() }

    var holdsUnlistedSignIns: Bool { environment.isAllowedBuild && items.isEmpty && !environment.repository.isUnread && environment.holdsSignIns() }

    func open() async throws {
        if isClosed { try await store { try $0.unlock() } }
    }

    func secretsOpened() async {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        await prepare()
        if visibilityRequest == nil, (try? await store { try $0.loadShowsCredentials() }) == true { publishHiding(false) }
        await linkCodesToTheirSignIns()
    }

    @discardableResult
    func setHidesCredentials(_ hides: Bool) async -> String? {
        let request = UUID(), wasHiding = hidesCredentials
        visibilityRequest = request
        if hides {
            publishHiding(true)
        }
        await prepare()
        guard request == visibilityRequest else { return nil }
        guard environment.isAllowedBuild else { return hides ? nil : HostWords.keyHidingFixed }
        if !hides {
            guard hidesCredentials else { return nil }
            guard await environment.confirm(L10n.string("turn off hiding keys and tokens from agents")) else {
                objectWillChange.send()
                return L10n.string("Keys and tokens stay hidden, because you didn't confirm the change.")
            }
        }
        guard request == visibilityRequest else { return nil }
        do {
            try await store { try $0.saveShowsCredentials(!hides) }
            if request == visibilityRequest { publishHiding(hides) }
            return nil
        } catch {
            let isKeptShown = (try? await store { try $0.loadShowsCredentials() }) == true
            if isKeptShown, !wasHiding, request == visibilityRequest { publishHiding(false) }
            objectWillChange.send()
            return error.localizedDescription
        }
    }

    private func publishHiding(_ hides: Bool) {
        guard hides != hidesCredentials else { return }
        hidesCredentials = hides
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    var isAllowedBuild: Bool { environment.isAllowedBuild }

    var offersTool: Bool { environment.isAllowedBuild && isEnabled && !items.isEmpty }

    var suffixes: PublicSuffixList { environment.suffixes() }

    func lock() {
        lockGeneration = UUID()
        isUnlocked = false
    }

    func authorize(_ request: VaultFillRequest) async -> Result<VaultFillGrant, VaultRefusal> {
        let host = VaultSite.host(of: request.origin)
        guard environment.isAllowedBuild, isEnabled else {
            return refuse(request, item: nil, "Yardlet's password manager is off in its settings.")
        }
        let origins = [request.origin] + request.framedBy
        let onSite = items.filter { VaultSite.matches($0.sites, origins: origins) }
        let able = onSite.filter { $0.has(request.kind) }
        let matching = able.isEmpty ? onSite : able
        let name = request.itemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        func isNamed(_ item: VaultItem) -> Bool {
            ([item.name, item.username] + (item.fields ?? []).map(\.value)).contains {
                !$0.isEmpty && $0.compare(name, options: [.caseInsensitive]) == .orderedSame
            }
        }
        if request.kind == .passkey, able.isEmpty, !onSite.isEmpty, name.isEmpty || onSite.contains(where: isNamed) {
            let signIns = onSite.filter { $0.hasPassword && (name.isEmpty || isNamed($0)) }
            guard !signIns.isEmpty else { return refuse(request, item: nil, "No passkey is saved for \(host).") }
            let code = onSite.contains(where: \.hasOneTimeCode)
            return refuse(request, item: nil, "No passkey is saved for \(host). " + signIns.map(Self.label).joined(separator: ", ")
                + " can sign in with a password" + (code ? " and a two-factor code" : "") + ": choose the page's other way "
                + "to sign in (such as “Try another way” or “Use your password”), then fill the password with kind login"
                + (code ? " and the code with kind one_time_code" : "") + ".", retry: .withChanges)
        }
        let item: VaultItem
        var chosen: (reason: String, among: Int)?
        if let id = request.itemID {
            guard let saved = onSite.first(where: { $0.id == id }) else {
                return refuse(request, item: nil, "The item the person saved is not for \(host).")
            }
            item = saved
        } else if !name.isEmpty {
            let here = matching.filter(isNamed)
            guard here.count < 2 else {
                return refuse(request, item: nil, "Several items for \(host) are named “\(name)”: "
                    + here.map(Self.label).joined(separator: ", ") + ". Name one by its username or another value in its parentheses.", retry: .withChanges)
            }
            guard var named = here.first ?? onSite.first(where: isNamed) ?? items.first(where: isNamed) else {
                return refuse(request, item: nil, "No saved item is named “\(name)”."
                    + (matching.isEmpty ? "" : " Items for \(host): " + matching.map(Self.label).joined(separator: ", ") + "."),
                    kind: .notFound, retry: matching.isEmpty ? .no : .withChanges)
            }
            if !named.has(request.kind), named.sites.isEmpty || onSite.contains(where: { $0.id == named.id }),
               let account = accountItem(of: named, having: request.kind, on: origins) {
                named = account
            }
            guard onSite.contains(where: { $0.id == named.id }) else {
                if named.sites.isEmpty {
                    guard named.has(request.kind) else {
                        return refuse(request, item: named, "“\(named.name)” has no site saved yet and holds nothing for a "
                            + "\(request.kind.rawValue) fill.", retry: .withChanges)
                    }
                    return refuseUnlinked(request, item: named, "“\(named.name)” has no site saved yet, so Yardlet does not "
                        + "fill it for an agent.", codes: [named])
                }
                let outside = origins.first { origin in !named.sites.contains { VaultSite.matches($0, origin: origin) } }
                let place = [outside ?? request.origin, request.framedBy.last ?? request.origin].map(VaultSite.host(of:))
                    .first { !$0.isEmpty } ?? host
                let title = describeTask(request.sessionID)?.title ?? L10n.string("A task")
                notify(L10n.string("Not filled on another site"),
                                   L10n.format("“%@” asked for “%@” on %@, which is not one of its sites.", title, named.name, place),
                                   request.sessionID)
                guard !request.framedBy.isEmpty else {
                    return refuse(request, item: named, "“\(named.name)” is not saved for \(host), so Yardlet did not fill it.")
                }
                return refuse(request, item: named, Self.framedRefusal(request) + " “\(named.name)” is not, so Yardlet did not fill it.")
            }
            item = named
        } else {
            guard let only = matching.first else {
                if !request.framedBy.isEmpty {
                    return refuseCode(request, item: nil, Self.framedRefusal(request) + " No saved item is.")
                }
                return refuseCode(request, item: nil, "No item is saved for \(host)."
                    + (request.kind == .login ? " If the page signs in through another site's account (a “Continue with "
                        + "Google” button, for one), that site's sign-in page may have one saved. Otherwise hand the tab to "
                        + "the person with browser_handoff; Yardlet offers to save a password they type there, for your "
                        + "next sign-in." : ""))
            }
            if matching.count == 1 {
                item = only
            } else if let pick = choose(among: matching, for: request) {
                item = pick.item
                chosen = (pick.reason, matching.count)
            } else {
                return refuse(request, item: nil, "Several items are saved for \(host): "
                    + matching.map(Self.label).joined(separator: ", ") + ". Name one with item, by its name, its username or another value in its parentheses.",
                    retry: .withChanges)
            }
        }
        switch request.kind {
        case .login where !item.hasPassword && item.username.isEmpty:
            return refuse(request, item: item, "“\(item.name)” has no username or password.")
        case .oneTimeCode where !item.hasOneTimeCode:
            return refuseCode(request, item: item, "“\(item.name)” has no one-time code set up.")
        case .passkey where !item.hasPasskey:
            return refuse(request, item: item, "“\(item.name)” has no passkey.")
        default:
            break
        }
        let asksAnyway = environment.isClosed() || item.policy == .everyTime || item.policy == .whileUnlocked && !isUnlocked
        if asksAnyway || request.afterAgentScript, environment.cannotAsk() {
            return refuse(request, item: item, Self.nobodyThere + " did not fill “\(item.name)”. "
                + (asksAnyway ? "" : Self.askedForScripts) + Self.whenNobodyIsThere, retry: .later)
        }
        let lockAtStart = lockGeneration
        let confirmation: VaultUse.Confirmation
        switch item.policy {
        case .always where !request.afterAgentScript:
            if environment.isClosed() { tellWaiting(request.sessionID, host: host, item: item) }
            confirmation = .always
        case .whileUnlocked where isUnlocked && !request.afterAgentScript:
            confirmation = .unlocked
        default:
            let title = describeTask(request.sessionID)?.title ?? L10n.string("A task")
            notify(L10n.string("Waiting for you to sign in"),
                               L10n.format("“%@” is waiting to sign in to %@ with “%@”.", title, host, item.name),
                               request.sessionID)
            let reason = request.afterAgentScript
                ? L10n.format("fill “%@” on %@ for “%@”, on a page where it ran its own scripts", item.name, host, title)
                : L10n.format("fill “%@” on %@ for “%@”", item.name, host, title)
            guard await environment.confirm(reason) else {
                guard request.afterAgentScript else {
                    return refuse(request, item: item, "The person at this \(HostWords.kind) did not confirm filling “\(item.name)”, "
                        + "so Yardlet did not fill it.")
                }
                return refuse(request, item: item, "You ran your own scripts on this page (browser_evaluate here or in a tab "
                    + "linked to it), so Yardlet asked the person before filling “\(item.name)”, and they did not confirm. "
                    + Self.afterScriptAgain)
            }
            if item.policy == .whileUnlocked && lockAtStart == lockGeneration { isUnlocked = true }
            confirmation = .touchID
        }
        let secret: VaultSecret?
        do {
            secret = try await checkedSecret(of: item)
        } catch is VaultChangedOutside {
            return refuse(request, item: item, "“\(item.name)”'s sites or agent use were changed outside Yardlet, so it fills "
                + "nothing until the person opens it in Yardlet's settings and saves it again.")
        } catch {
            return refuse(request, item: item, "Yardlet could not read “\(item.name)” from \(HostWords.passwordStore).")
        }
        guard isEnabled, stillMatches(item),
              lockAtStart == lockGeneration else {
            return refuse(request, item: item, "The vault changed before the fill completed.")
        }
        var grant = VaultFillGrant(item: item, confirmedBy: confirmation, chosen: chosen)
        switch request.kind {
        case .login:
            grant.username = item.username.isEmpty ? nil : item.username
            grant.password = secret?.password
            grant.secretFields = secret?.fields
        case .oneTimeCode:
            guard let code = secret?.oneTimeCode else {
                return refuse(request, item: item, "“\(item.name)” has no one-time code set up.")
            }
            grant.code = OneTimeCode.code(for: code, at: environment.now(), hmac: environment.hmac)
        case .passkey:
            guard let passkey = secret?.passkey else { return refuse(request, item: item, "“\(item.name)” has no passkey.") }
            grant.passkey = passkey
        case .newPassword:
            return refuse(request, item: item, "A new password is made for a sign-up form, not filled from “\(item.name)”.")
        }
        return .success(grant)
    }

    private func tellWaiting(_ sessionID: UUID, host: String, item: VaultItem) {
        notify(L10n.string("Waiting for you to sign in"),
               L10n.format("“%@” is waiting to sign in to %@ with “%@”.",
                           describeTask(sessionID)?.title ?? L10n.string("A task"), host, item.name), sessionID)
    }

    func refusalToKeepASetup(_ request: VaultFillRequest) -> VaultRefusal? {
        guard isClosed, environment.cannotAsk() else { return nil }
        let host = VaultSite.host(of: request.origin)
        guard case let .failure(refusal) = refuse(
            request, item: nil, Self.nobodyThere + " kept nothing of the two-factor setup that \(host) shows. "
                + Self.whenNobodyIsThere, retry: .later) else { return nil }
        return refusal
    }

    func openForCodes(on origin: String, sessionID: UUID) async {
        guard isClosed, !environment.cannotAsk(),
              let item = items(for: origin).first(where: \.hasOneTimeCode) else { return }
        tellWaiting(sessionID, host: VaultSite.host(of: origin), item: item)
        try? await open()
    }

    static let previousPasswordsKept = 5

    func makePassword(rules: String?, minLength: Int, maxLength: Int) -> String? {
        VaultPasswordGenerator.generate(rules: rules.flatMap(PasswordRules.init), fieldMinLength: minLength,
                                        fieldMaxLength: maxLength, random: environment.randomBytes)
    }

    func randomBytes(_ count: Int) -> [UInt8]? { environment.randomBytes(count) }

    func writeFile(_ data: Data, to file: URL) throws { try environment.writeFile(data, file) }

    func authorizeNewPassword(_ request: VaultFillRequest, username: String) async -> Result<VaultUse.Confirmation, VaultRefusal> {
        let host = VaultSite.host(of: request.origin)
        guard environment.isAllowedBuild, isEnabled else {
            return refuse(request, item: nil, "Yardlet's password manager is off in its settings.").map { _ in .always }
        }
        guard let site = VaultSite.suggestion(for: request.origin, suffixes: suffixes) else {
            return refuse(request, item: nil, "Yardlet saves new passwords only for https sites, so it made none for \(host).")
                .map { _ in .always }
        }
        if !request.framedBy.isEmpty, !VaultSite.matches([site], origins: request.framedBy) {
            return refuse(request, item: nil, "The field is in a frame from \(host) on a page that is not on \(site). Yardlet "
                + "makes a password in a frame only when the pages around it are on the frame's site, so it made none.")
                .map { _ in .always }
        }
        let here = items(for: request.origin)
        let name = request.itemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let saved = here.first { item in
            !name.isEmpty && (item.name.compare(name, options: .caseInsensitive) == .orderedSame
                || item.username.compare(name, options: .caseInsensitive) == .orderedSame)
                || !username.isEmpty && item.username.compare(username, options: .caseInsensitive) == .orderedSame
        }
        if let saved {
            return refuse(request, item: saved, "\(Self.label(saved)) is already saved for \(host). Yardlet makes a new "
                + "password only for a new account; changing a saved one is for the person at this \(HostWords.kind), so hand them the tab.")
                .map { _ in .always }
        }
        if request.afterAgentScript || environment.isClosed(), environment.cannotAsk() {
            return refuse(request, item: nil, Self.nobodyThere + " made no password for \(host). "
                + (environment.isClosed() ? "" : Self.askedForScripts) + Self.whenNobodyIsThere, retry: .later)
                .map { _ in .always }
        }
        guard request.afterAgentScript else { return .success(.always) }
        let title = describeTask(request.sessionID)?.title ?? L10n.string("A task")
        notify(L10n.string("Waiting for you to sign in"),
               L10n.format("“%@” is waiting to make a password for %@.", title, host), request.sessionID)
        guard await environment.confirm(L10n.format("make a password for %@ for “%@”, on a page where it ran its own scripts",
                                                   host, title)) else {
            return refuse(request, item: nil, "You ran your own scripts on this page (browser_evaluate here or in a tab "
                + "linked to it), so Yardlet asked the person before making a password, and they did not confirm. "
                + Self.afterScriptAgain)
                .map { _ in .always }
        }
        return .success(.touchID)
    }

    func recordRefusal(_ request: VaultFillRequest, _ message: String) {
        _ = refuse(request, item: nil, message)
    }

    @discardableResult
    func presaveMadePassword(_ password: String, origin: String, username: String, name: String? = nil,
                             into presaved: UUID? = nil, taskID: UUID? = nil) async throws -> VaultItem {
        await beginChange()
        defer { endChange() }
        guard let site = VaultSite.suggestion(for: origin, suffixes: suffixes) else {
            throw VaultRefusal(message: "Yardlet saves new passwords only for https sites.")
        }
        let here = items(for: origin)
        let taken = !username.isEmpty && here.contains { $0.id != presaved && $0.username == username }
        if let presaved, var item = here.first(where: { $0.id == presaved }) {
            if item.username.isEmpty, !taken { item.username = username }
            var secret = (try await trustedSecret(of: item)) ?? VaultSecret()
            secret.password = password
            try await saveItem(item, secret: secret)
            logMadePassword(item, .saved, origin: origin, taskID: taskID,
                            "Saved a new made password before the page took it, in the item made on this page before.")
            return item
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let item = VaultItem(name: trimmed.isEmpty ? VaultSite.host(of: origin) : trimmed, sites: [site],
                             username: taken ? "" : username)
        try await saveItem(item, secret: VaultSecret(password: password))
        logMadePassword(item, .saved, origin: origin, taskID: taskID, "Saved a made password before the page took it.")
        return item
    }

    func deleteMadePassword(_ itemID: UUID, origin: String, taskID: UUID? = nil, _ reason: String) async throws {
        await beginChange()
        defer { endChange() }
        let item = items.first { $0.id == itemID }
        try await deleteItem(itemID)
        if let item { logMadePassword(item, .deleted, origin: origin, taskID: taskID, reason) }
    }

    func logMadePassword(_ item: VaultItem, _ outcome: VaultUse.Outcome, origin: String, taskID: UUID? = nil,
                         _ reason: String) {
        let task = taskID.flatMap(describeTask)
        environment.repository.appendUse(VaultUse(
            at: environment.now(), taskID: taskID, taskTitle: task?.title, harness: task?.harness, itemID: item.id,
            itemName: item.name, origin: origin, kinds: [VaultFillKind.newPassword.rawValue], outcome: outcome,
            reason: reason, confirmedBy: nil))
    }

    func record(_ grant: VaultFillGrant, for request: VaultFillRequest, filled kinds: [String], failure: String? = nil) {
        log(request, item: grant.item, kinds: kinds, outcome: failure == nil ? .filled : .refused,
            reason: failure, confirmedBy: grant.confirmedBy)
        if failure == nil { noteUsed(grant.item.id) }
    }

    func noteUsed(_ itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].lastUsedAt = environment.now()
        environment.repository.saveItems(items)
    }

    func updatePasskeyCount(of itemID: UUID, to count: Int) async {
        await beginChange()
        defer { endChange() }
        try? await store { store in
            guard var secret = try store.load(itemID), secret.passkey != nil else { return }
            secret.passkey?.signCount = count
            try store.save(secret, for: itemID)
        }
    }

    private func accountItem(of item: VaultItem, having kind: VaultFillKind, on origins: [String]) -> VaultItem? {
        let account = items.filter { other in
            other.id != item.id && other.has(kind) && other.isSameAccount(as: item)
                && VaultSite.matches(other.sites, origins: origins)
        }
        return account.count == 1 ? account[0] : nil
    }

    private func choose(among candidates: [VaultItem], for request: VaultFillRequest) -> (item: VaultItem, reason: String)? {
        let host = VaultSite.host(of: request.origin).lowercased()
        func one(_ items: [VaultItem]) -> VaultItem? { items.count == 1 ? items[0] : nil }
        let values = Set(request.pageAccounts.fieldValues.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        if let item = one(candidates.filter { !$0.username.isEmpty && values.contains($0.username.lowercased()) }) {
            return (item, "the page's username field holds its username")
        }
        if let item = one(candidates.filter { $0.username.count >= 4
            && Self.text(request.pageAccounts.text, holds: $0.username) }) {
            return (item, "the page shows its username")
        }
        let last = environment.repository.allUses().last { use in
            use.taskID == request.sessionID && use.outcome == .filled && use.itemID != nil
                && VaultSite.host(of: use.origin).lowercased() == host
        }
        if let used = items.first(where: { $0.id == last?.itemID }),
           let item = one(candidates.filter { $0.id == used.id || $0.isSameAccount(as: used) }) {
            return (item, "this task filled it here last")
        }
        if let item = one(candidates.filter { $0.name.lowercased() == host || $0.sites.contains { $0.lowercased() == host } }) {
            return (item, "it was saved on \(host)")
        }
        return nil
    }

    static func text(_ text: String, holds username: String) -> Bool {
        let characters = Array(text)
        func isName(_ index: Int) -> Bool {
            guard characters.indices.contains(index) else { return false }
            let character = characters[index]
            if character.isLetter || character.isNumber || "_@+-".contains(character) { return true }
            return character == "." && [index - 1, index + 1].allSatisfy { characters.indices.contains($0)
                && (characters[$0].isLetter || characters[$0].isNumber) }
        }
        var start = text.startIndex
        while let found = text.range(of: username, options: .caseInsensitive, range: start..<text.endIndex) {
            let lower = text.distance(from: text.startIndex, to: found.lowerBound)
            let upper = text.distance(from: text.startIndex, to: found.upperBound)
            if !isName(lower - 1), !isName(upper) { return true }
            start = found.upperBound
        }
        return false
    }

    static func label(_ item: VaultItem) -> String {
        item.identity.isEmpty ? "“\(item.name)”" : "“\(item.name)” (\(item.identity))"
    }

    private func refuseCode(_ request: VaultFillRequest, item: VaultItem?, _ message: String)
        -> Result<VaultFillGrant, VaultRefusal> {
        let onItsSite = request.framedBy.isEmpty || VaultSite.suggestion(for: request.origin, suffixes: suffixes)
            .map { VaultSite.matches([$0], origins: request.framedBy) } == true
        let codes = request.kind == .oneTimeCode && onItsSite ? unlinkedCodeItems(for: request.origin) : []
        guard !codes.isEmpty else { return refuse(request, item: item, message) }
        return refuseUnlinked(request, item: item, message + " " + codes.map(Self.label).joined(separator: ", ")
            + " may be its two-factor code, saved with no site.", codes: codes)
    }

    private func refuseUnlinked(_ request: VaultFillRequest, item: VaultItem?, _ message: String, codes: [VaultItem])
        -> Result<VaultFillGrant, VaultRefusal> {
        let site = VaultSite.suggestion(for: request.origin, suffixes: suffixes) ?? VaultSite.host(of: request.origin)
        return refuse(request, item: item, message + " Ask the person to link \(codes.count == 1 ? "it" : "the right one") to "
            + "\(site) in Yardlet's Settings → Passwords, under “Two-factor codes with no site”, or to fill it once from the "
            + "two-factor code bar in this task's browser panel; later fills here then work.",
            details: ["unlinkedCodes": .array(codes.map { .string($0.name) }), "site": .string(site)])
    }

    private static func framedRefusal(_ request: VaultFillRequest) -> String {
        func name(_ origin: String) -> String {
            let host = VaultSite.host(of: origin)
            return host.isEmpty ? "a sandboxed document" : host
        }
        let around = request.framedBy.map(name)
        return "The field is in a frame from \(name(request.origin)) inside "
            + (around.count == 1 ? "a page of \(around[0])" : "pages of " + around.joined(separator: ", ")) + ". Yardlet "
            + "fills a field in a frame only from an item saved for every one of them."
    }

    private static let nobodyThere = "This \(HostWords.kind) is locked, so nobody can confirm there that it is them, and Yardlet"

    private static let askedForScripts = "It has to ask only because you ran your own scripts on this page (browser_evaluate "
        + "here or in a tab linked to it). " + afterScriptAgain + " "

    private static let whenNobodyIsThere = "Hand the tab to the person with browser_handoff (they can sign in from a paired "
        + "device), or try again once they are back at this \(HostWords.kind)."

    private static let afterScriptAgain = "Close the other tabs linked to it (one of them opened the other, directly or "
        + "through other tabs), reload the page (browser_navigate to its address) and fill it without running scripts first."

    private func refuse(_ request: VaultFillRequest, item: VaultItem?, _ message: String,
                        kind: AgentToolFailure.Kind = .refused, retry: AgentToolFailure.Retry = .no,
                        details: [String: ToolJSON] = [:]) -> Result<VaultFillGrant, VaultRefusal> {
        log(request, item: item, kinds: [request.kind.rawValue], outcome: .refused, reason: message, confirmedBy: nil)
        return .failure(VaultRefusal(message: message, failure: AgentToolFailure(kind, retry: retry, details: details)))
    }

    private func log(_ request: VaultFillRequest, item: VaultItem?, kinds: [String], outcome: VaultUse.Outcome,
                     reason: String?, confirmedBy: VaultUse.Confirmation?) {
        let task = describeTask(request.sessionID)
        environment.repository.appendUse(VaultUse(
            at: environment.now(), taskID: request.sessionID, taskTitle: task?.title, harness: task?.harness,
            itemID: item?.id, itemName: item?.name, origin: request.origin, kinds: kinds, outcome: outcome,
            reason: reason, confirmedBy: confirmedBy))
    }

    func items(for origin: String) -> [VaultItem] {
        guard environment.isAllowedBuild, isEnabled else { return [] }
        return items.filter { item in item.sites.contains { VaultSite.matches($0, origin: origin) } }
    }

    func update(forUnnamed password: String, origin: String, fields: [VaultFormField] = [],
                excluding: UUID? = nil) async -> VaultUnnamedUpdate {
        await beginChange()
        defer { endChange() }
        return await unnamedUpdate(password, origin: origin, fields: fields, excluding: excluding)
    }

    func unnamedUpdate(_ password: String, origin: String, fields: [VaultFormField], excluding: UUID?) async -> VaultUnnamedUpdate {
        let here = items(for: origin).filter { $0.id != excluding && $0.admits(fields) }
            .sorted { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
        for holding in isClosed ? [] : here where await secret(of: holding.id)?.password == password {
            return VaultUnnamedUpdate(item: holding, holdsIt: true, choices: here)
        }
        return VaultUnnamedUpdate(item: here.first { $0.username.isEmpty } ?? here.first(where: \.hasPassword) ?? here.first,
                                  holdsIt: false, choices: here)
    }

    func unlinkedCodeItems(for origin: String) -> [VaultItem] {
        guard environment.isAllowedBuild, isEnabled,
              let site = VaultSite.suggestion(for: origin, suffixes: suffixes) else { return [] }
        return items.filter { $0.sites.isEmpty && $0.hasOneTimeCode && VaultSite.isNamed(site, by: $0.name, suffixes: suffixes) }
    }

    var unlinkedCodes: [VaultItem] { items.filter { $0.sites.isEmpty && $0.hasOneTimeCode } }

    @discardableResult
    func linkCodesToTheirSignIns() async -> [VaultItem] {
        await beginChange()
        defer { endChange() }
        return await linkSavedCodes()
    }

    @discardableResult
    func linkSavedCodes() async -> [VaultItem] {
        guard environment.isAllowedBuild, isEnabled else { return [] }
        let codes = unlinkedCodes.filter { !$0.username.isEmpty }
        guard !codes.isEmpty else { return [] }
        let suffixes = self.suffixes
        let pairs = codes.compactMap { code -> (code: VaultItem, signIn: UUID, sites: [String])? in
            let signIns = items.compactMap { item -> (UUID, [String])? in
                guard item.hasPassword || item.hasPasskey, item.isSameAccount(as: code) else { return nil }
                let named = item.sites.filter { VaultSite.isNamed($0, by: code.name, suffixes: suffixes) }
                return named.isEmpty ? nil : (item.id, named)
            }
            guard signIns.count == 1 else { return nil }
            return (code, signIns[0].0, signIns[0].1)
        }
        var linked: [VaultItem] = []
        for pair in pairs where pairs.filter({ $0.signIn == pair.signIn }).count == 1 {
            guard !items.contains(where: { $0.hasOneTimeCode && $0.isSameAccount(as: pair.code)
                && $0.sites.contains(where: pair.sites.contains) }) else { continue }
            var item: VaultItem?
            for site in pair.sites { item = await linkItem(pair.code.id, to: site) }
            if let item { linked.append(item) }
        }
        return linked
    }

    func suggestedSites(for codes: [VaultItem]) -> [UUID: String] {
        let suffixes = self.suffixes
        let uses = environment.repository.allUses()
        var suggested: [UUID: String] = [:]
        for code in codes {
            let others = items.filter { $0.id != code.id && !$0.sites.isEmpty }
            let ordered = others.filter { $0.isSameAccount(as: code) } + others.filter { !$0.isSameAccount(as: code) }
            let suffix = " (\(code.username))"
            let name = code.name.hasSuffix(suffix) ? String(code.name.dropLast(suffix.count)) : code.name
            suggested[code.id] = ordered.lazy.flatMap(\.sites).first { VaultSite.isNamed($0, by: code.name, suffixes: suffixes) }
                ?? others.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }?.sites.first
                ?? uses.reversed().lazy.filter { $0.itemID == code.id }
                    .compactMap { VaultSite.suggestion(for: $0.origin, suffixes: suffixes) }.first
        }
        return suggested
    }

    @discardableResult
    func link(_ itemID: UUID, to site: String) async -> VaultItem? {
        await beginChange()
        defer { endChange() }
        return await linkItem(itemID, to: site)
    }

    private func linkItem(_ itemID: UUID, to site: String) async -> VaultItem? {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return nil }
        if !items[index].sites.contains(site) {
            guard var secret = try? await trustedSecret(of: items[index]) else { return nil }
            secret.savedSites = items[index].sites + [site]
            guard (try? await store { [secret] in try $0.save(secret, for: itemID) }) != nil else { return nil }
            items[index].sites.append(site)
            environment.repository.saveItems(items)
        }
        return items[index]
    }

    func valuesForPerson(_ item: VaultItem, origin: String, codeOnly: Bool = false) async throws -> VaultFillGrant? {
        guard environment.isAllowedBuild, isEnabled, let item = items.first(where: { $0.id == item.id }) else { return nil }
        let read: VaultSecret?
        do {
            read = try await checkedSecret(of: item)
        } catch is VaultChangedOutside {
            throw Self.changedMeanwhile(item)
        } catch {
            read = nil
        }
        guard let secret = read else { throw VaultRefusal(message: HostWords.passwordUnreadable) }
        var grant = VaultFillGrant(item: item, confirmedBy: .person)
        grant.username = item.username.isEmpty ? nil : item.username
        grant.password = codeOnly ? nil : secret.password
        grant.secretFields = codeOnly ? nil : secret.fields
        let account = secret.oneTimeCode == nil ? accountItem(of: item, having: .oneTimeCode, on: [origin]) : nil
        var codeSecret = secret.oneTimeCode
        if let account { codeSecret = try? await checkedSecret(of: account)?.oneTimeCode }
        grant.code = codeSecret.map { code(for: $0) }
        grant.codeSites = account?.sites
        if grant.password != nil || grant.secretFields != nil, !item.sites.contains(where: { VaultSite.matches($0, origin: origin) }) {
            guard await environment.confirm(L10n.format("fill “%@” on %@, which is not one of its sites",
                                                        item.name, VaultSite.host(of: origin))) else { return nil }
            grant.confirmedBy = .touchID
        }
        guard isEnabled else { return nil }
        guard stillMatches(item), account.map(stillMatches) ?? true else { throw Self.changedMeanwhile(item) }
        return grant
    }

    private static func changedMeanwhile(_ item: VaultItem) -> VaultRefusal {
        VaultRefusal(message: L10n.format(
            "“%@” was changed, so nothing was filled. Check and save it in Settings → Passwords, then try again.", item.name))
    }

    func passkeyForPerson(_ item: VaultItem, origin: String, isConfirmed: Bool = false) async -> PersonPasskey {
        guard environment.isAllowedBuild, isEnabled, let item = items.first(where: { $0.id == item.id }), item.hasPasskey
        else { return .unavailable }
        guard VaultPasskeyAuthenticator.isSecure(origin) else { return .otherSite }
        let passkey: VaultPasskey
        do {
            guard let saved = try await checkedSecret(of: item)?.passkey else { return .unreadable }
            passkey = saved
        } catch is VaultChangedOutside {
            return .unavailable
        } catch {
            return .unreadable
        }
        let host = VaultSite.host(of: origin)
        guard VaultPasskeyAuthenticator.host(host, mayUse: passkey.relyingPartyID) else { return .otherSite }
        let reason = L10n.format("sign in to %@ with the passkey in “%@”", host, item.name)
        var isConfirmed = isConfirmed
        if !isConfirmed { isConfirmed = await environment.confirm(reason) }
        guard isConfirmed, isEnabled, stillMatches(item) else { return .unavailable }
        return .passkey(passkey)
    }

    enum PersonPasskey {
        case passkey(VaultPasskey)
        case otherSite
        case unreadable
        case unavailable
    }

    func passwordForCopy(of itemID: UUID) async -> String? {
        guard isAllowedBuild, isEnabled,
              await confirmPerson(L10n.string("copy the saved password")) else { return nil }
        guard isEnabled, let item = items.first(where: { $0.id == itemID }), item.hasPassword else { return nil }
        let password = try? await checkedSecret(of: item)?.password
        return isEnabled ? password : nil
    }

    func pickerItems(for origin: String?, matching query: String, kind: VaultPickerKind? = nil, first: UUID? = nil)
        -> (here: [VaultItem], elsewhere: [VaultItem]) {
        guard environment.isAllowedBuild, isEnabled else { return ([], []) }
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let byAccount: (VaultItem, VaultItem) -> Bool = { a, b in
            let order = a.accountTitle.localizedStandardCompare(b.accountTitle)
            return order == .orderedSame ? a.name.localizedStandardCompare(b.name) == .orderedAscending : order == .orderedAscending
        }
        let found = items.filter { $0.offers(kind) && $0.matches(query) }.sorted(by: byAccount)
        let site = origin.map { origin in found.filter { $0.sites.contains { VaultSite.matches($0, origin: origin) } } } ?? []
        let lead = site.first { $0.id == first } ?? site.max { ($0.lastUsedAt ?? .distantPast) < ($1.lastUsedAt ?? .distantPast) }
        let here = site.filter { $0.id == lead?.id } + site.filter { $0.id != lead?.id }
        guard searching else { return (here, []) }
        let elsewhere = found.filter { item in !here.contains { $0.id == item.id } }
        return (here, elsewhere)
    }

    func code(for secret: OneTimeCodeSecret, at date: Date? = nil) -> String {
        OneTimeCode.code(for: secret, at: date ?? environment.now(), hmac: environment.hmac)
    }

    func secret(of itemID: UUID) async -> VaultSecret? {
        try? await store { try $0.load(itemID) }
    }

    func confirmPerson(_ reason: String) async -> Bool {
        guard isClosed else { return await environment.confirm(reason) }
        return (try? await open()) != nil && !isClosed
    }

    var offersWallet: Bool { environment.isAllowedBuild && isWalletEnabled }

    var wallet: VaultWallet { storedWallet ?? VaultWallet() }

    var isWalletRead: Bool { storedWallet != nil }

    var isWalletLocked: Bool { storedWallet == nil && isClosed && environment.holdsWallet() }

    func openWallet() async throws {
        await beginChange()
        defer { endChange() }
        _ = try await readWallet()
    }

    @discardableResult
    func loadWallet() async -> VaultWallet {
        if let storedWallet { return storedWallet }
        await beginChange()
        defer { endChange() }
        return (try? await readWallet()) ?? VaultWallet()
    }

    func readWallet() async throws -> VaultWallet {
        guard let wallet = try await readableWallet() else { throw VaultRefusal(message: HostWords.walletUnreadable) }
        return wallet
    }

    private func readableWallet() async throws -> VaultWallet? {
        if let storedWallet { return storedWallet }
        let wallet = try await store { try $0.loadWallet() } ?? VaultWallet()
        guard !wallet.isEmpty || !isWalletLocked else { return nil }
        keep(wallet)
        return wallet
    }

    private func keep(_ wallet: VaultWallet) {
        objectWillChange.send()
        storedWallet = wallet
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    func saveAddress(_ address: VaultAddress, openedAs original: VaultAddress? = nil) async throws {
        await beginChange()
        defer { endChange() }
        var wallet = try await readWallet()
        let index = wallet.addresses.firstIndex { $0.id == address.id }
        if let original, index.map({ wallet.addresses[$0] }) != original { throw VaultRefusal.changedElsewhere }
        if let index {
            wallet.addresses[index] = address
        } else {
            wallet.addresses.append(address)
        }
        try await storeWallet(wallet)
    }

    func saveCard(_ card: VaultCard, openedAs original: VaultCard? = nil) async throws {
        await beginChange()
        defer { endChange() }
        var wallet = try await readWallet()
        let index = wallet.cards.firstIndex { $0.id == card.id }
        if let original, index.map({ wallet.cards[$0] }) != original { throw VaultRefusal.changedElsewhere }
        if let index {
            wallet.cards[index] = card
        } else {
            wallet.cards.append(card)
        }
        try await storeWallet(wallet)
    }

    func deleteWalletEntry(_ id: UUID) async throws {
        await beginChange()
        defer { endChange() }
        var wallet = try await readWallet()
        wallet.addresses.removeAll { $0.id == id }
        wallet.cards.removeAll { $0.id == id }
        try await storeWallet(wallet)
    }

    func deleteWallet() async throws {
        await beginChange()
        defer { endChange() }
        try await storeWallet(VaultWallet())
    }

    func storeWallet(_ wallet: VaultWallet) async throws {
        try await store { try $0.saveWallet(wallet.isEmpty ? nil : wallet) }
        keep(wallet)
    }

    func allUses() -> [VaultUse] { environment.repository.allUses() }

    func uses(of itemID: UUID, limit: Int = 20) -> [VaultUse] {
        Array(environment.repository.uses(of: itemID, limit: .max)
            .filter { $0.outcome == .filled || $0.outcome == .refused }.prefix(limit))
    }

    private func stillMatches(_ item: VaultItem) -> Bool {
        items.contains { $0.id == item.id && $0.username == item.username && $0.fields == item.fields
            && $0.sites == item.sites && $0.policy == item.policy }
    }

    private func checkedSecret(of item: VaultItem) async throws -> VaultSecret? {
        await beginChange()
        defer { endChange() }
        guard stillMatches(item) else { throw VaultChangedOutside() }
        return try await trustedSecret(of: item)
    }

    func trustedSecret(of item: VaultItem) async throws -> VaultSecret? {
        guard var secret = try await store({ try $0.load(item.id) }) else { return nil }
        guard let sites = secret.savedSites, let policy = secret.savedPolicy else {
            secret.savedSites = item.sites
            secret.savedPolicy = item.policy
            try? await store { [secret] in try $0.save(secret, for: item.id) }
            return secret
        }
        guard sites == item.sites, policy == item.policy else {
            notify(L10n.string("A password item changed outside Yardlet"),
                   L10n.format("“%@” has sites or an agent use Yardlet did not save, so it fills nothing. Open it in Settings → Passwords to check it and save it.", item.name),
                   nil)
            throw VaultChangedOutside()
        }
        return secret
    }

    func save(_ item: VaultItem, secret: VaultSecret) async throws {
        await beginChange()
        defer { endChange() }
        try await saveItem(item, secret: secret)
    }

    func saveItem(_ item: VaultItem, secret: VaultSecret) async throws {
        var item = item
        var secret = secret
        secret.savedSites = item.sites
        secret.savedPolicy = item.policy
        if let stored = try await store({ [id = item.id] in try $0.load(id) }), let old = stored.password, !old.isEmpty,
           let new = secret.password, !new.isEmpty, new != old {
            let earlier = (secret.previousPasswords ?? stored.previousPasswords ?? []).filter { $0.password != old && $0.password != new }
            secret.previousPasswords = Array(([VaultPreviousPassword(password: old, replacedAt: environment.now())] + earlier)
                .prefix(Self.previousPasswordsKept))
        }
        let fields = (secret.fields ?? []).filter { !$0.value.isEmpty }
        secret.fields = fields.isEmpty ? nil : fields
        item.hasPassword = !(secret.password ?? "").isEmpty
        item.hasOneTimeCode = secret.oneTimeCode != nil
        item.hasPasskey = secret.passkey != nil
        if !item.hasPasskey { item.passkeyMadeAt = nil }
        try await store { [id = item.id, secret] in try $0.save(secret, for: id) }
        let hadItems = !items.isEmpty
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
        environment.repository.saveItems(items)
        if !hadItems { onToolsChanged?() }
    }

    func delete(_ itemID: UUID) async throws {
        await beginChange()
        defer { endChange() }
        try await deleteItem(itemID)
    }

    private func deleteItem(_ itemID: UUID) async throws {
        try await store { try $0.delete(itemID) }
        items.removeAll { $0.id == itemID }
        environment.repository.saveItems(items)
        if items.isEmpty { onToolsChanged?() }
    }

    @discardableResult
    func clear() async throws -> [String] {
        await beginChange()
        defer { endChange() }
        let passkeySites = items.filter(\.hasPasskey).flatMap(\.sites)
        let kept = try await readableWallet() ?? VaultWallet()
        try await store { try $0.deleteAll(keeping: kept.isEmpty ? nil : kept) }
        environment.repository.removeAll()
        items = []
        lock()
        onTurnedOff?()
        onToolsChanged?()
        return passkeySites
    }
}
