import Foundation
import YardletAgentTools

/// Where items' secrets are kept: the login keychain on macOS (`KeychainVaultSecretStore`), memory
/// in tests and QA runs.
protocol VaultSecretStoring: Sendable {
    func load(_ id: UUID) throws -> VaultSecret?
    func save(_ secret: VaultSecret, for id: UUID) throws
    func delete(_ id: UUID) throws
    /// Every item, the wallet's too.
    func deleteAll() throws
    /// The person's addresses and cards (design §18), one item beside the vault's; nil saves none.
    func loadWallet() throws -> VaultWallet?
    func saveWallet(_ wallet: VaultWallet?) throws
    /// Whether the person turned off hiding keys and tokens from agents (`VaultCenter.hidesCredentials`). Not one of
    /// the vault's items: emptying the vault leaves it.
    func loadShowsCredentials() throws -> Bool
    func saveShowsCredentials(_ shows: Bool) throws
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

/// One use of an item, as the usage log keeps it (design §6.3). No value is ever written here.
struct VaultUse: Codable, Equatable, Sendable {
    /// A fill, or what became of a password Yardlet made (design §15): kept in an item, or its item deleted.
    enum Outcome: String, Codable, Sendable { case filled, refused, saved, deleted }
    /// How the fill was allowed.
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

/// The items (no secrets) and their usage log.
protocol VaultRepository {
    func loadItems() -> [VaultItem]
    func saveItems(_ items: [VaultItem])
    func appendUse(_ use: VaultUse)
    func uses(of itemID: UUID, limit: Int) -> [VaultUse]
    /// Every use the log keeps, oldest first.
    func allUses() -> [VaultUse]
    func removeAll()
}

/// `~/.yardlet/vault/items.json` and `usage.jsonl` (90 days). An items file this build cannot read is
/// kept aside before a save replaces it, and saves are written on `StateFileWriter`'s queue (`StateFile`).
final class FileVaultRepository: VaultRepository {
    let directory: URL
    private let keepUses: TimeInterval
    private let encodeUses: @Sendable ([VaultUse]) throws -> Data
    private var history: [VaultUse]

    struct Snapshot: Sendable {
        let items: [VaultItem]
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
        Snapshot(items: loadItems(), uses: allUses())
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
        (try? StateFile.read(itemsURL) { try Self.decoder.decode([VaultItem].self, from: $0) }) ?? []
    }

    func saveItems(_ items: [VaultItem]) {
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
        guard let text = try? String(contentsOf: usesURL, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { try? Self.decoder.decode(VaultUse.self, from: Data($0.utf8)) }
    }

    func uses(of itemID: UUID, limit: Int) -> [VaultUse] {
        return Array(history.filter { $0.itemID == itemID }.suffix(limit).reversed())
    }

    func allUses() -> [VaultUse] {
        return history
    }

    func removeAll() {
        // After any save of the items still on its way, which would otherwise bring them back.
        StateFile.save(itemsURL) { nil }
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

/// What an agent's `browser_fill_credential` fills.
enum VaultFillKind: String, Sendable {
    case login
    case oneTimeCode = "one_time_code"
    case passkey
    /// A new password Yardlet makes for a sign-up form, saved as a new item (design §15).
    case newPassword = "new_password"
}

/// What the key button's list offers (design §16): what a fill into the page's field puts there.
enum VaultPickerKind: Sendable {
    /// A password or username field: the sign-ins.
    case signIn
    /// A one-time code field: the two-factor codes.
    case code
}

extension VaultItem {
    /// Whether the item has what a list of this kind offers: a password or passkey for a sign-in, a code for a code
    /// field. Every item, for a page whose field says neither.
    func offers(_ kind: VaultPickerKind?) -> Bool {
        switch kind {
        case .signIn: hasPassword || hasPasskey
        case .code: hasOneTimeCode
        case nil: true
        }
    }
}

private extension VaultItem {
    /// Whether the item has what a fill of this kind needs.
    func has(_ kind: VaultFillKind) -> Bool {
        switch kind {
        case .login: hasPassword
        case .oneTimeCode: hasOneTimeCode
        case .passkey: hasPasskey
        // Made for a new account, not filled from an item.
        case .newPassword: false
        }
    }

    /// Whether two items are one account's: the same username apart from case. An item with none is no account.
    func isSameAccount(as other: VaultItem) -> Bool {
        !username.isEmpty && username.compare(other.username, options: .caseInsensitive) == .orderedSame
    }
}

/// One fill an agent asks for: the page's origin comes from the browser, never from the model.
struct VaultFillRequest: Sendable {
    var sessionID: UUID
    var itemName: String?
    var kind: VaultFillKind
    /// The origin of the document the field is in.
    var origin: String
    /// For a field inside a frame, the origins of the frames around it, from the one that holds it to the tab's main
    /// frame; empty for a field of the main frame. A fill takes only an item whose sites hold each of these too (design
    /// §6.2).
    var framedBy: [String] = []
    /// The agent ran its own scripts in the document to fill, or in a tab linked to it by `window.opener`: a script
    /// set there before the fill could take the value, so the person confirms whatever the item's policy.
    var afterAgentScript = false
    /// What the page says of the account it signs in to, for a fill that names no item on a site with several.
    var pageAccounts = VaultPageAccounts()
    /// The item the person just saved the page's two-factor setup in (design §20), which the fill takes.
    var itemID: UUID?
}

/// What a sign-in page says of its account (design §5.1): the values of its form's username fields, hidden ones
/// too (a password step keeps the account typed on the step before), and the page's text, which a password step
/// often shows the account in. They stay in Yardlet: only the item they pick, and why, reach the agent.
struct VaultPageAccounts: Sendable {
    var fieldValues: [String] = []
    var text = ""
}

/// The values for one allowed fill. They go into the page and nowhere else.
struct VaultFillGrant {
    var item: VaultItem
    var username: String?
    var password: String?
    /// The sign-in's other secrets beside its password (`VaultSecret.fields`), which fill with it.
    var secretFields: [VaultFormField]?
    var code: String?
    /// The sites of the item `code` came from when it is another item of the same account (`valuesForPerson`): a frame
    /// takes the code only where those sites hold it too (design §6.2).
    var codeSites: [String]?
    var passkey: VaultPasskey?
    var confirmedBy: VaultUse.Confirmation
    /// Why Yardlet took this item of the site's several when the agent named none, and how many there were.
    var chosen: (reason: String, among: Int)?
}

/// A refused fill, in words for the agent, and what calling again can do: naming another item, or nothing until the
/// person or a setting changes something.
struct VaultRefusal: Error, Equatable {
    var message: String
    var failure = AgentToolFailure(.refused, retry: .no)
}

/// An item whose sites or agent policy in `items.json` are not the ones saved with its secret.
struct VaultChangedOutside: Error {}

/// Where a password sent with no username goes (`VaultCenter.update(forUnnamed:origin:fields:excluding:)`).
struct VaultUnnamedUpdate: Equatable {
    /// The item updating takes; nil when the page has none, and a new item is saved.
    var item: VaultItem?
    /// `item` holds the password already, so nothing is asked.
    var holdsIt: Bool
    /// The page's items the person may update instead, `item` among them.
    var choices: [VaultItem]
}

/// The vault for agents (docs/BROWSER_VAULT_DESIGN.md): the person's items, whether the vault is on,
/// the decision for each fill, and the usage log. The page work is `BrowserAgentTools`'s.
@MainActor
final class VaultCenter: ObservableObject {
    struct Environment {
        var secrets: any VaultSecretStoring
        var repository: any VaultRepository
        /// Read only when a site is suggested or checked, not when the app starts.
        var suffixes: @Sendable () -> PublicSuffixList = { .bundled }
        /// The keyed hash TOTP codes need (CryptoKit on macOS).
        var hmac: OneTimeCode.HMAC
        /// Only a team-signed build keeps its items behind the keychain's code requirement (design §4.3).
        var isAllowedBuild: Bool
        var checkBuild: (@Sendable () async -> Bool)?
        /// Asks the person at this Mac (Touch ID, or the login password) and says whether they confirmed.
        var confirm: @MainActor (_ reason: String) async -> Bool = { _ in false }
        /// Secure random bytes for new passwords (`SecRandomCopyBytes` on macOS).
        var randomBytes: VaultPasswordGenerator.RandomBytes = VaultPasswordGenerator.systemRandomBytes
        var now: () -> Date = Date.init
        var defaults: UserDefaults = .yardlet
    }

    static let enabledKey = "Yardlet.vault.enabled"
    static let walletEnabledKey = "Yardlet.vault.wallet.enabled"
    static let didChangeNotification = Notification.Name("Yardlet.VaultCenter.didChange")

    private var visibilityRequest: UUID?
    private var lockGeneration = UUID()
    private var preparation: Task<Void, Never>?
    private let secretQueue = DispatchQueue(label: "Yardlet.vault.secrets", qos: .userInitiated)
    private var changingSecrets = false
    private var waitingChanges: [CheckedContinuation<Void, Never>] = []

    // Keep each read-modify-write together through its publication on the main actor.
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
    @Published private(set) var items: [VaultItem]
    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            environment.defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { lock(); onTurnedOff?() }
            onToolsChanged?()
        }
    }
    /// Whether the browser panel saves and fills addresses and cards (design §18).
    @Published var isWalletEnabled: Bool {
        didSet {
            guard isWalletEnabled != oldValue else { return }
            environment.defaults.set(isWalletEnabled, forKey: Self.walletEnabledKey)
        }
    }
    private var storedWallet: VaultWallet?
    /// Whether browser tool results hide text shaped like keys and tokens (`CredentialText`). Only the person turns it
    /// off, with Touch ID or the login password, from Settings or from the approval card of an agent's
    /// `update_setting`, and the choice is kept in Yardlet's keychain item
    /// rather than in its preferences, which a task's commands can write. A build that is not team-signed always hides.
    @Published private(set) var hidesCredentials: Bool
    /// Whether a "while unlocked" item fills without asking. Touch ID unlocks it; the screen locking
    /// or the Mac sleeping locks it (design §6.4).
    private(set) var isUnlocked = false
    /// The task's title and harness, for the usage log and the words the person sees.
    var describeTask: @MainActor (UUID) -> (title: String, harness: String)? = { _ in nil }
    /// A system notification that opens the task when clicked (the app sets it).
    var notify: @MainActor (_ title: String, _ body: String, _ taskID: UUID?) -> Void = { _, _, _ in }
    /// The tool list a task gets may have changed (on, off, first or last item).
    var onToolsChanged: (() -> Void)?
    /// The vault was turned off: anything armed for a fill is let go (passkey authenticators).
    var onTurnedOff: (() -> Void)?

    init(environment: Environment, savedItems: [VaultItem]? = nil) {
        self.environment = environment
        items = savedItems ?? environment.repository.loadItems()
        isEnabled = environment.defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        isWalletEnabled = environment.defaults.object(forKey: Self.walletEnabledKey) as? Bool ?? true
        hidesCredentials = true
    }

    /// Until the build and its saved preference are known, the vault keeps credentials hidden.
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

    /// Hides keys and tokens again, or stops hiding them once the person at this Mac confirmed it.
    func setHidesCredentials(_ hides: Bool) async {
        let request = UUID()
        visibilityRequest = request
        if hides {
            // Scrub tool results immediately, including while a previous confirmation is outstanding.
            publishHiding(true)
        }
        await prepare()
        guard request == visibilityRequest, environment.isAllowedBuild else { return }
        if !hides {
            guard hidesCredentials else { return }
            guard await environment.confirm(L10n.string("turn off hiding keys and tokens from agents")) else {
                objectWillChange.send()
                return
            }
        }
        guard request == visibilityRequest else { return }
        do {
            try await store { try $0.saveShowsCredentials(!hides) }
            if request == visibilityRequest { publishHiding(hides) }
        } catch {
            objectWillChange.send()
        }
    }

    private func publishHiding(_ hides: Bool) {
        guard hides != hidesCredentials else { return }
        hidesCredentials = hides
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    var isAllowedBuild: Bool { environment.isAllowedBuild }

    /// Whether tasks get `browser_fill_credential`: a team-signed build with the vault on and an item in it.
    var offersTool: Bool { environment.isAllowedBuild && isEnabled && !items.isEmpty }

    var suffixes: PublicSuffixList { environment.suffixes() }

    func lock() {
        lockGeneration = UUID()
        isUnlocked = false
    }

    // MARK: Agent fills

    /// Decides one agent fill and, when allowed, gives the values. A refusal is logged here; a grant
    /// is logged by `record(_:for:filled:)` once the page took it.
    func authorize(_ request: VaultFillRequest) async -> Result<VaultFillGrant, VaultRefusal> {
        let host = VaultSite.host(of: request.origin)
        guard environment.isAllowedBuild, isEnabled else {
            return refuse(request, item: nil, "Yardlet's password manager is off in its settings.")
        }
        // A field inside a frame takes only an item whose sites hold the page around the frame too (design §6.2).
        let origins = [request.origin] + request.framedBy
        let onSite = items.filter { VaultSite.matches($0.sites, origins: origins) }
        // A site's password and its two-factor code are often two items (a code brought over from an
        // authenticator app keeps an item of its own), so only the items that have what is asked for are
        // weighed, unless none has it.
        let able = onSite.filter { $0.has(request.kind) }
        let matching = able.isEmpty ? onSite : able
        let name = request.itemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Several accounts on one site often share its name (an import names items by site), so an item
        // is named by its name or its username.
        // An item's other fields tell apart accounts of one username (an AWS account ID, design §17).
        func isNamed(_ item: VaultItem) -> Bool {
            ([item.name, item.username] + (item.fields ?? []).map(\.value)).contains {
                !$0.isEmpty && $0.compare(name, options: [.caseInsensitive]) == .orderedSame
            }
        }
        // A page that offers a passkey first (Google's sign-in, for one) mostly signs in with a password too: with no
        // passkey saved for the site, the agent hears which of its items can sign in the other way.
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
            // The password and the code of one account are often two items, so an item here or with no site that
            // lacks what is asked for gives way to the site's one item of the same username that has it.
            if !named.has(request.kind), named.sites.isEmpty || onSite.contains(where: { $0.id == named.id }),
               let account = accountItem(of: named, having: request.kind, on: origins) {
                named = account
            }
            guard onSite.contains(where: { $0.id == named.id }) else {
                // An item with no site yet, such as a code from an authenticator app, is for no page until the
                // person links it to one; asking for it is no phishing sign.
                if named.sites.isEmpty {
                    guard named.has(request.kind) else {
                        return refuse(request, item: named, "“\(named.name)” has no site saved yet and holds nothing for a "
                            + "\(request.kind.rawValue) fill.", retry: .withChanges)
                    }
                    return refuseUnlinked(request, item: named, "“\(named.name)” has no site saved yet, so Yardlet does not "
                        + "fill it for an agent.", codes: [named])
                }
                // An item named for another site: a page asking for it is a phishing sign, so the person hears of it,
                // with the page that is not the item's (a frame's own, or the page around it).
                // A sandboxed frame has no host to name: the page the person sees around it is named instead.
                let outside = origins.first { origin in !named.sites.contains { VaultSite.matches($0, origin: origin) } }
                let place = [outside ?? request.origin, request.framedBy.last ?? request.origin].map(VaultSite.host(of:))
                    .first { !$0.isEmpty } ?? host
                let title = describeTask(request.sessionID)?.title ?? L10n.string("A task")
                notify(L10n.string("Not filled on another site"),
                                   L10n.format("“%@” asked for “%@” on %@, which is not one of its sites.", title, named.name, place),
                                   request.sessionID)
                // Its own sites stay unsaid: a name guessed on one page would otherwise tell where it signs in. In a frame,
                // which of the two pages is not the item's stays unsaid for the same reason.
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
        let lockAtStart = lockGeneration
        let confirmation: VaultUse.Confirmation
        switch item.policy {
        case .always where !request.afterAgentScript:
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
                    return refuse(request, item: item, "The person at this Mac did not confirm filling “\(item.name)”, "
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
            return refuse(request, item: item, "Yardlet could not read “\(item.name)” from the keychain.")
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

    // MARK: New passwords (design §15)

    /// How many replaced passwords an item keeps.
    static let previousPasswordsKept = 5

    /// A strong password for a new-password field, within the site's `passwordrules` and the field's
    /// `minlength` and `maxlength` (0 or less for none); nil when the system's random source fails.
    func makePassword(rules: String?, minLength: Int, maxLength: Int) -> String? {
        VaultPasswordGenerator.generate(rules: rules.flatMap(PasswordRules.init), fieldMinLength: minLength,
                                        fieldMaxLength: maxLength, random: environment.randomBytes)
    }

    /// Bytes from the system's secure random source (a backup's recovery key); nil when it fails.
    func randomBytes(_ count: Int) -> [UInt8]? { environment.randomBytes(count) }

    /// Decides an agent's new password for a sign-up form whose username field holds `username`. It goes into
    /// a new item; a saved item of that username or of the name asked for is the person's to change, since
    /// Yardlet cannot tell whether the site took a change, and the person's update after it is what makes
    /// a new password the item's.
    /// A page where the agent ran its own scripts asks the person first, as a saved password's fill does.
    func authorizeNewPassword(_ request: VaultFillRequest, username: String) async -> Result<VaultUse.Confirmation, VaultRefusal> {
        let host = VaultSite.host(of: request.origin)
        guard environment.isAllowedBuild, isEnabled else {
            return refuse(request, item: nil, "Yardlet's password manager is off in its settings.").map { _ in .always }
        }
        guard let site = VaultSite.suggestion(for: request.origin, suffixes: suffixes) else {
            return refuse(request, item: nil, "Yardlet saves new passwords only for https sites, so it made none for \(host).")
                .map { _ in .always }
        }
        // The new item keeps the field's site alone, so a field in a frame takes one only on a page of that site.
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
                + "password only for a new account; changing a saved one is for the person at this Mac, so hand them the tab.")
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

    /// Logs an agent's fill refused outside `authorize`, such as a new password for a form that sends elsewhere.
    func recordRefusal(_ request: VaultFillRequest, _ message: String) {
        _ = refuse(request, item: nil, message)
    }

    /// Keeps a password Yardlet made the moment it goes into a page (Chrome's presave): in `presaved`, an
    /// item this page took a made password into before, else in a new item for the site named `name` (its
    /// host by default). Beside a saved item of the same username, the new item goes without the username,
    /// as Chrome's does, so the saved password stays the one filled until the person updates it.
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

    /// Deletes the item a made password was presaved in, which the page certainly did not take (it moved on first,
    /// or had no field for it), or which went into another item.
    func deleteMadePassword(_ itemID: UUID, origin: String, taskID: UUID? = nil, _ reason: String) async throws {
        await beginChange()
        defer { endChange() }
        let item = items.first { $0.id == itemID }
        try await deleteItem(itemID)
        if let item { logMadePassword(item, .deleted, origin: origin, taskID: taskID, reason) }
    }

    /// Logs what became of a password Yardlet made (design §15), never the value, so that one missing later can be
    /// traced: where it was kept, the form's submission, an update, or why its item was deleted.
    func logMadePassword(_ item: VaultItem, _ outcome: VaultUse.Outcome, origin: String, taskID: UUID? = nil,
                         _ reason: String) {
        let task = taskID.flatMap(describeTask)
        environment.repository.appendUse(VaultUse(
            at: environment.now(), taskID: taskID, taskTitle: task?.title, harness: task?.harness, itemID: item.id,
            itemName: item.name, origin: origin, kinds: [VaultFillKind.newPassword.rawValue], outcome: outcome,
            reason: reason, confirmedBy: nil))
    }

    /// Logs a fill the page took (or failed to take after the grant), and counts the item as used.
    func record(_ grant: VaultFillGrant, for request: VaultFillRequest, filled kinds: [String], failure: String? = nil) {
        log(request, item: grant.item, kinds: kinds, outcome: failure == nil ? .filled : .refused,
            reason: failure, confirmedBy: grant.confirmedBy)
        if failure == nil { noteUsed(grant.item.id) }
    }

    /// Counts an item as used now, by an agent's fill or the person's: the key button's list puts the one used last
    /// first, as Chrome's list at a field does.
    func noteUsed(_ itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].lastUsedAt = environment.now()
        environment.repository.saveItems(items)
    }

    /// A passkey's signature count after the site accepted it.
    func updatePasskeyCount(of itemID: UUID, to count: Int) async {
        await beginChange()
        defer { endChange() }
        try? await store { store in
            guard var secret = try store.load(itemID), secret.passkey != nil else { return }
            secret.passkey?.signCount = count
            try store.save(secret, for: itemID)
        }
    }

    /// The page's one other item of `item`'s account that has what a fill of `kind` needs: a site's password and its
    /// two-factor code are often two items of one account (design §14.3). `origins` are the field's document and, in a
    /// frame, the pages around it, all of which the item's sites hold (`VaultSite.matches(_:origins:)`). Nil when there
    /// is none or more than one, or the item has no username to tell its account by.
    private func accountItem(of item: VaultItem, having kind: VaultFillKind, on origins: [String]) -> VaultItem? {
        let account = items.filter { other in
            other.id != item.id && other.has(kind) && other.isSameAccount(as: item)
                && VaultSite.matches(other.sites, origins: origins)
        }
        return account.count == 1 ? account[0] : nil
    }

    /// Of a site's several items, the one a fill that names none means, as Chrome fills a site's best match: the account
    /// the page asks for, by its username field and then by its text; else the item this task filled on this host
    /// last, or that item's account (a code after its sign-in); else the one item saved on this very host. Nil when
    /// none of these leaves exactly one.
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

    /// Whether `text` holds `username` whole, apart from case: not as a part of a longer name or address
    /// (`ada` is not in `ada.lovelace@example.com`), while a sentence's full stop after it does not count.
    static func text(_ text: String, holds username: String) -> Bool {
        let characters = Array(text)
        func isName(_ index: Int) -> Bool {
            guard characters.indices.contains(index) else { return false }
            let character = characters[index]
            if character.isLetter || character.isNumber || "_@+-".contains(character) { return true }
            // A dot inside a name joins two of its parts; at the end of a sentence it does not.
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

    /// An item as a refusal lists it: its name, and the username that tells apart items of one name.
    static func label(_ item: VaultItem) -> String {
        item.identity.isEmpty ? "“\(item.name)”" : "“\(item.name)” (\(item.identity))"
    }

    /// A refused code, naming the codes with no site the code bar offers on this page, if any. A field in a frame hears
    /// of them only when the pages around it are the frame's site too (design §6.2): an agent on another site's page that
    /// frames a sign-in would otherwise learn which codes the vault holds for that sign-in's site.
    private func refuseCode(_ request: VaultFillRequest, item: VaultItem?, _ message: String)
        -> Result<VaultFillGrant, VaultRefusal> {
        let onItsSite = request.framedBy.isEmpty || VaultSite.suggestion(for: request.origin, suffixes: suffixes)
            .map { VaultSite.matches([$0], origins: request.framedBy) } == true
        let codes = request.kind == .oneTimeCode && onItsSite ? unlinkedCodeItems(for: request.origin) : []
        guard !codes.isEmpty else { return refuse(request, item: item, message) }
        return refuseUnlinked(request, item: item, message + " " + codes.map(Self.label).joined(separator: ", ")
            + " may be its two-factor code, saved with no site.", codes: codes)
    }

    /// A refusal over codes with no site (design §14.3): it says how the person links one to the page's site, in
    /// Settings → Passwords or by filling it once from the code bar, and its failure names the codes and the site.
    private func refuseUnlinked(_ request: VaultFillRequest, item: VaultItem?, _ message: String, codes: [VaultItem])
        -> Result<VaultFillGrant, VaultRefusal> {
        let site = VaultSite.suggestion(for: request.origin, suffixes: suffixes) ?? VaultSite.host(of: request.origin)
        return refuse(request, item: item, message + " Ask the person to link \(codes.count == 1 ? "it" : "the right one") to "
            + "\(site) in Yardlet's Settings → Passwords, under “Two-factor codes with no site”, or to fill it once from the "
            + "two-factor code bar in this task's browser panel; later fills here then work.",
            details: ["unlinkedCodes": .array(codes.map { .string($0.name) }), "site": .string(site)])
    }

    /// The start of a refusal of a field in a frame (design §6.2): the field's document and the pages around it, without
    /// saying which of them an item is not saved for.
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

    /// How a fill the person did not confirm after the agent's scripts goes without them: a script in a linked tab can
    /// reach the page's next document while that tab is open.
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

    // MARK: The person's own fills and edits

    /// The items for a page, for the address field's key button (design §8.3).
    func items(for origin: String) -> [VaultItem] {
        guard environment.isAllowedBuild, isEnabled else { return [] }
        return items.filter { item in item.sites.contains { VaultSite.matches($0, origin: origin) } }
    }

    /// The item a password sent with no username updates (design §15, a reset or change dialog, a password-only step),
    /// as Chrome's password manager matches such a form (`GetMatchForUpdating`): the page's item that holds it already,
    /// else its item with no username, else its item with a password, the one used last first. The page's other items
    /// are the choices the person may update instead, as Chrome's update bubble lists the site's saved usernames.
    func update(forUnnamed password: String, origin: String, fields: [VaultFormField] = [],
                excluding: UUID? = nil) async -> VaultUnnamedUpdate {
        await beginChange()
        defer { endChange() }
        return await unnamedUpdate(password, origin: origin, fields: fields, excluding: excluding)
    }

    /// The caller holds the change gate while comparing passwords.
    func unnamedUpdate(_ password: String, origin: String, fields: [VaultFormField], excluding: UUID?) async -> VaultUnnamedUpdate {
        let here = items(for: origin).filter { $0.id != excluding && $0.admits(fields) }
            .sorted { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
        for holding in here where await secret(of: holding.id)?.password == password {
            return VaultUnnamedUpdate(item: holding, holdsIt: true, choices: here)
        }
        return VaultUnnamedUpdate(item: here.first { $0.username.isEmpty } ?? here.first(where: \.hasPassword) ?? here.first,
                                  holdsIt: false, choices: here)
    }

    /// The two-factor codes with no site yet whose name names the page's site (`Vercel` on vercel.com), as an
    /// authenticator app's import leaves them (design §14.3). The code bar offers them when none of the
    /// site's own items has a code; none fills until the person picks one there, which saves the site.
    func unlinkedCodeItems(for origin: String) -> [VaultItem] {
        guard environment.isAllowedBuild, isEnabled,
              let site = VaultSite.suggestion(for: origin, suffixes: suffixes) else { return [] }
        return items.filter { $0.sites.isEmpty && $0.hasOneTimeCode && VaultSite.isNamed(site, by: $0.name, suffixes: suffixes) }
    }

    /// The two-factor codes with no site, which Settings → Passwords lists for the person to link.
    var unlinkedCodes: [VaultItem] { items.filter { $0.sites.isEmpty && $0.hasOneTimeCode } }

    /// Links each code with no site to the sign-in of its account, where nothing else could be meant (design §14.3):
    /// the one item with a password or passkey whose username is the code's and one of whose sites the code's name
    /// names, which no other such code goes to and whose account has no code on those sites yet. The code keeps the
    /// sites the sign-in has saved, never one made up from its name. Runs as the vault opens and after an import.
    /// Returns the items it linked.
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

    /// The site Settings → Passwords suggests for each code with no site, for the person to check before it is saved:
    /// a site of a saved item that the code's name names (its account's first), else a site of an item saved under
    /// the code's name, else the site of the latest page the code was asked for. A code none of these points to gets
    /// no suggestion: a site is never made up from the name alone.
    func suggestedSites(for codes: [VaultItem]) -> [UUID: String] {
        let suffixes = self.suffixes
        let uses = environment.repository.allUses()
        var suggested: [UUID: String] = [:]
        for code in codes {
            let others = items.filter { $0.id != code.id && !$0.sites.isEmpty }
            let ordered = others.filter { $0.isSameAccount(as: code) } + others.filter { !$0.isSameAccount(as: code) }
            // An import names a second code of one issuer after its account too.
            let suffix = " (\(code.username))"
            let name = code.name.hasSuffix(suffix) ? String(code.name.dropLast(suffix.count)) : code.name
            suggested[code.id] = ordered.lazy.flatMap(\.sites).first { VaultSite.isNamed($0, by: code.name, suffixes: suffixes) }
                ?? others.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }?.sites.first
                ?? uses.reversed().lazy.filter { $0.itemID == code.id }
                    .compactMap { VaultSite.suggestion(for: $0.origin, suffixes: suffixes) }.first
        }
        return suggested
    }

    /// Saves a site for an item the person chose on one of its pages, as "Autofill and save" does in other
    /// password managers. Returns the item as saved.
    @discardableResult
    func link(_ itemID: UUID, to site: String) async -> VaultItem? {
        await beginChange()
        defer { endChange() }
        return await linkItem(itemID, to: site)
    }

    private func linkItem(_ itemID: UUID, to site: String) async -> VaultItem? {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return nil }
        if !items[index].sites.contains(site) {
            // The secret keeps the sites it may go to; one whose item changed outside Yardlet takes none.
            guard var secret = try? await trustedSecret(of: items[index]) else { return nil }
            secret.savedSites = items[index].sites + [site]
            guard (try? await store { [secret] in try $0.save(secret, for: itemID) }) != nil else { return nil }
            items[index].sites.append(site)
            environment.repository.saveItems(items)
        }
        return items[index]
    }

    /// The values for the person's own fill: they chose the item from the key button's list or the code bar, so its
    /// agent policy does not apply. The code is the one current now, the item's or, when it has none, that of the
    /// page's one other item of the same account (design §14.3). An item chosen for a page that is not one of its
    /// sites gives its password only once the person confirms with Touch ID, as Chrome confirms and Bitwarden warns
    /// first: filling it hands it to that page, as it does the sign-in's other secrets. Its code needs nothing, as copying it from Settings →
    /// Passwords does not (design §16). `codeOnly` leaves the password out. Nil when the person did not confirm.
    func valuesForPerson(_ item: VaultItem, origin: String, codeOnly: Bool = false) async -> VaultFillGrant? {
        // The item as saved now: a list or bar drawn before a site was saved in it holds it as it was.
        guard environment.isAllowedBuild, isEnabled, let item = items.first(where: { $0.id == item.id }),
              let secret = try? await checkedSecret(of: item) else { return nil }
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
        guard isEnabled, stillMatches(item),
              account.map(stillMatches) ?? true else { return nil }
        return grant
    }

    /// The item's passkey for the person's own sign-in on the page in front of them, chosen from the key button's list
    /// or the page's menu: only for a secure page the passkey's relying party allows (WebAuthn's RP ID check), and after the
    /// person confirms with Touch ID, as Safari and Chrome verify the person before a passkey signs in (Yardlet's
    /// authenticator tells the site the user was verified, `VaultPasskeyAuthenticator.options`). Nil when it may not.
    func passkeyForPerson(_ item: VaultItem, origin: String) async -> PersonPasskey {
        guard environment.isAllowedBuild, isEnabled, let item = items.first(where: { $0.id == item.id }), item.hasPasskey,
              let passkey = try? await checkedSecret(of: item)?.passkey else { return .unavailable }
        let host = VaultSite.host(of: origin)
        // WebAuthn runs only in a secure context, and only for the relying party's own hosts: neither is asked about.
        guard VaultPasskeyAuthenticator.isSecure(origin), VaultPasskeyAuthenticator.host(host, mayUse: passkey.relyingPartyID)
        else { return .otherSite }
        guard await environment.confirm(L10n.format("sign in to %@ with the passkey in “%@”", host, item.name)),
              isEnabled, stillMatches(item) else { return .unavailable }
        return .passkey(passkey)
    }

    /// What `passkeyForPerson` gives: the passkey, or none because it is another site's, or none for another reason
    /// (the person did not confirm, the vault is off, the item changed).
    enum PersonPasskey {
        case passkey(VaultPasskey)
        case otherSite
        case unavailable
    }

    /// A copy can be pasted anywhere, so it requires the same confirmation as revealing a password in Settings.
    func passwordForCopy(of itemID: UUID) async -> String? {
        guard isAllowedBuild, isEnabled,
              await confirmPerson(L10n.string("copy the saved password")) else { return nil }
        guard isEnabled, let item = items.first(where: { $0.id == itemID }), item.hasPassword else { return nil }
        let password = try? await checkedSecret(of: item)?.password
        return isEnabled ? password : nil
    }

    /// The key button's list for a page (design §16): the page's own items and, for a search, every other item it
    /// finds by name, username or site. `kind` keeps to the items that give what the page's field takes, a sign-in or
    /// a two-factor code (the code bar's list). The page's items come as Chrome orders a site's sign-ins: the one used
    /// last first, the rest by account (`VaultItem.accountTitle`); the item the person filled on the sign-in's earlier
    /// step comes before them (design §17). The list is the person's: no tool gives it to an agent.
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

    /// The code a secret gives at a moment (now by default), as an authenticator app shows it.
    func code(for secret: OneTimeCodeSecret, at date: Date? = nil) -> String {
        OneTimeCode.code(for: secret, at: date ?? environment.now(), hmac: environment.hmac)
    }

    /// The saved secret, for the item sheet once the person confirmed (showing the password).
    func secret(of itemID: UUID) async -> VaultSecret? {
        try? await store { try $0.load(itemID) }
    }

    func confirmPerson(_ reason: String) async -> Bool {
        await environment.confirm(reason)
    }

    // MARK: Addresses and cards (design §18)

    /// Whether the browser panel offers to save and fill the person's addresses and cards: on by default, as Chrome's
    /// and Safari's are, and only in a build whose keychain items trust its team alone (design §4.3).
    var offersWallet: Bool { environment.isAllowedBuild && isWalletEnabled }

    /// The addresses and cards, read from the keychain the first time they are needed.
    var wallet: VaultWallet { storedWallet ?? VaultWallet() }

    @discardableResult
    func loadWallet() async -> VaultWallet {
        if let storedWallet { return storedWallet }
        await beginChange()
        defer { endChange() }
        return (try? await readWallet()) ?? VaultWallet()
    }

    func readWallet() async throws -> VaultWallet {
        if let storedWallet { return storedWallet }
        let wallet = try await store { try $0.loadWallet() } ?? VaultWallet()
        objectWillChange.send()
        storedWallet = wallet
        return wallet
    }

    func saveAddress(_ address: VaultAddress) async throws {
        await beginChange()
        defer { endChange() }
        var wallet = try await readWallet()
        if let index = wallet.addresses.firstIndex(where: { $0.id == address.id }) {
            wallet.addresses[index] = address
        } else {
            wallet.addresses.append(address)
        }
        try await storeWallet(wallet)
    }

    func saveCard(_ card: VaultCard) async throws {
        await beginChange()
        defer { endChange() }
        var wallet = try await readWallet()
        if let index = wallet.cards.firstIndex(where: { $0.id == card.id }) {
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

    /// Deletes every address and card, and their keychain item.
    func deleteWallet() async throws {
        await beginChange()
        defer { endChange() }
        try await storeWallet(VaultWallet())
    }

    func storeWallet(_ wallet: VaultWallet) async throws {
        try await store { try $0.saveWallet(wallet.isEmpty ? nil : wallet) }
        objectWillChange.send()
        storedWallet = wallet
    }

    /// Every entry the usage log keeps, oldest first.
    func allUses() -> [VaultUse] { environment.repository.allUses() }

    /// The item's fills and refusals, latest first, for the item sheet's "Recent use"; what became of a made password
    /// stays in the log for tracing.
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

    /// The item's secret, if the sites and agent policy `items.json` gives the item are the ones Yardlet saved with the
    /// secret; a secret saved before they were kept with it takes the item's now. Otherwise the person hears of it
    /// and it throws `VaultChangedOutside`.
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

    /// Adds or replaces an item and its secret, which keeps the item's sites and agent policy with it.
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
            // A password it replaces stays in the item's previous ones (design §15).
            let earlier = (secret.previousPasswords ?? stored.previousPasswords ?? []).filter { $0.password != old && $0.password != new }
            secret.previousPasswords = Array(([VaultPreviousPassword(password: old, replacedAt: environment.now())] + earlier)
                .prefix(Self.previousPasswordsKept))
        }
        let fields = (secret.fields ?? []).filter { !$0.value.isEmpty }
        secret.fields = fields.isEmpty ? nil : fields
        item.hasPassword = !(secret.password ?? "").isEmpty
        item.hasOneTimeCode = secret.oneTimeCode != nil
        item.hasPasskey = secret.passkey != nil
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

    /// Empties the vault: every secret, item and use. Returns the sites that hold a Yardlet passkey,
    /// which only the person can remove there.
    @discardableResult
    func clear() async throws -> [String] {
        await beginChange()
        defer { endChange() }
        let passkeySites = items.filter(\.hasPasskey).flatMap(\.sites)
        // The addresses and cards have their own Delete All (design §18).
        let kept = try await readWallet()
        try await store { store in
            try store.deleteAll()
            try store.saveWallet(kept.isEmpty ? nil : kept)
        }
        environment.repository.removeAll()
        items = []
        lock()
        onTurnedOff?()
        onToolsChanged?()
        return passkeySites
    }
}
