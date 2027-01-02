import Foundation
import Observation

enum MailboxPreference {
    static let key = "YardletMailbox"
    static let notificationsKey = "YardletMailNotifications"
    static let cursorsKey = "Yardlet.mailboxCursors"
    static let promotionsKey = "Yardlet.mailGroupsPromotions"
    static let recentSearchesKey = "Yardlet.mailRecentSearches"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        SidebarTabReading.isOn(.mail, legacyKey: key, in: defaults)
    }

    static func notifies(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: notificationsKey) as? Bool ?? true
    }

    static func prefersGroupedPromotions(in defaults: UserDefaults?) -> Bool {
        defaults?.object(forKey: promotionsKey) as? Bool ?? groupsPromotionsAtFirst
    }

#if os(macOS) || os(Windows)
    static let groupsPromotionsAtFirst = true
#else
    static let groupsPromotionsAtFirst = false
#endif
}

@MainActor @Observable
final class MailboxCenter {
    private(set) var isEnabled = false
    private(set) var accounts: [MailAccount] = []
    var accountsReading = AccountsReading.known
    @ObservationIgnored var readAccountsAgain: (@MainActor () -> Void)?
    var threads: [MailThreadSummary] = []
    var isLoading = false
    var failures: [UUID: MailFailure] = [:]
    var folders: [UUID: [MailFolder]] = [:] {
        didSet {
            for id in Set(folders.keys).union(oldValue.keys) where folders[id] != oldValue[id] {
                folderIndex[id] = folders[id].map(MailFolderIndex.init)
            }
        }
    }
    private(set) var folderIndex: [UUID: MailFolderIndex] = [:]
    var folderLists: [MailboxSelection: [MailThreadSummary]] = [:]
    var loadingFolders: Set<MailboxSelection> = []
    var listFailures: [MailboxSelection: MailFailure] = [:]
    var moreFailures: [MailboxSelection: MailFailure] = [:]
    var moreInboxFailures: [UUID: MailFailure] = [:]
    var stalledMore: Set<MailboxSelection> = []
    var hasUnseenMail = false
    @ObservationIgnored var unseenThreads: Set<MailThreadKey> = []

    var inboxNextPages: [UUID: String] = [:]
    var folderNextPages: [MailboxSelection: String] = [:]
    var inboxes: [UUID: [MailThreadSummary]] = [:]
    var promotions: [UUID: [MailThreadSummary]] = [:]
    var promotionNextPages: [UUID: String] = [:]
    var promotionThreads: [MailThreadSummary] = []
    var prefersGroupedPromotions: Bool
    var splitInboxes: Set<UUID> = []
    var promotionFailures: [UUID: MailFailure] = [:]
    var recentSearches: [MailSearchQuery] = []
    var favorites: [MailFavorite] = []
    private(set) var reach: [UUID: Reach] = [:]
    var pictureSenders: [UUID: [String]] = [:]
    var unsubscribes: [UUID: [String: Unsubscribing]] = [:]
    var signatures: [UUID: String] = [:]

    @ObservationIgnored var pictureStore: MailPictureSendersStore
    @ObservationIgnored var signatureStore: MailSignaturesStore
    @ObservationIgnored let recipientDirectory = MailRecipientDirectory()
    @ObservationIgnored var searchContacts: (@Sendable (String) async -> [MailAddress])?
    @ObservationIgnored var draftAgents: (@MainActor () -> [MailAIDraftAgentChoice])?
    @ObservationIgnored var aiDrafter: (any MailAIDrafting)?
    @ObservationIgnored private var signatureObserver: NSObjectProtocol?
    @ObservationIgnored var loadingMore: Set<MailboxSelection> = []
    @ObservationIgnored var transports: [UUID: any MailAccountTransport] = [:]
    @ObservationIgnored var opened: [MailThreadKey: MailThread] = [:]
    @ObservationIgnored var openedOrder: [MailThreadKey] = []
    @ObservationIgnored var generation = 0
    @ObservationIgnored var regroupings = 0
    @ObservationIgnored let changeLog = MailChangeLog()
    @ObservationIgnored var unreadHeld: [UUID: [String: MailUnreadHeld]] = [:]
    @ObservationIgnored var fileReads: [UUID: MailFileRead] = [:]
    @ObservationIgnored var fileGeneration = 0
    @ObservationIgnored var fileReadsEnded: (@MainActor () -> Void)?
    @ObservationIgnored var watches: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var delayedWatches: Set<UUID> = []
    @ObservationIgnored var isWatching = false
    @ObservationIgnored private var visibleWindows: Set<UUID> = []
    @ObservationIgnored let defaults: UserDefaults?
    @ObservationIgnored var memoryCursors: [String: String] = [:]
    @ObservationIgnored var announce: (@MainActor ([MailThreadSummary]) -> Void)?
    @ObservationIgnored var watchInterval: Duration = .seconds(60)
    @ObservationIgnored let writing = MailWritingStore()
    @ObservationIgnored let undo: MailUndoStack
    @ObservationIgnored var undoing: Task<MailChangeOutcome?, Never>?
    @ObservationIgnored private var writers: [Writer] = []
    @ObservationIgnored var readers: [Writer] = []
    @ObservationIgnored var lastChosen: MailboxSelection?
    @ObservationIgnored var keepsFavorites: (@MainActor ([MailFavorite], [MailFavorite]) async throws -> MailFavoritesAnswer)?

    struct Writer {
        weak var window: MailWindowState?
    }

    struct Reach: Equatable {
        let abilities: MailAbilities
        let readsAttachments: Bool
    }

    static let openedLimit = 30
    static let longestWatchWait: Duration = .seconds(600)

    init(defaults: UserDefaults? = .yardlet, toastTimer: @escaping MailUndoStack.Timer = MailUndoStack.sleeping) {
        self.defaults = defaults
        prefersGroupedPromotions = MailboxPreference.prefersGroupedPromotions(in: defaults)
        undo = MailUndoStack(timer: toastTimer)
        recentSearches = MailRecentSearches(defaults: defaults).load()
        favorites = MailFavoritesStore(defaults: defaults).load()
        pictureStore = MailPictureSendersStore(defaults: defaults)
        pictureSenders = pictureStore.load()
        signatureStore = MailSignaturesStore(defaults: defaults)
        signatures = signatureStore.load()
        if let defaults {
            signatureObserver = NotificationCenter.default.addObserver(
                forName: MailSignaturesStore.didChangeNotification, object: defaults, queue: nil
            ) { [weak self] _ in
                Task { @MainActor in self?.reloadSignatures() }
            }
        }
    }

    func transport(for accountID: UUID) -> (any MailAccountTransport)? {
        _ = reach
        return transports[accountID]
    }

    func abilities(of accountID: UUID) -> MailAbilities { transport(for: accountID)?.abilities ?? .basic }

    var isShown: Bool { !visibleWindows.isEmpty }

    func setVisible(_ visible: Bool, window: UUID) {
        if visible {
            visibleWindows.insert(window)
            noteShown()
        } else {
            visibleWindows.remove(window)
        }
    }

    func follow(_ window: MailWindowState) {
        writers.removeAll { $0.window == nil || $0.window === window }
        writers.append(Writer(window: window))
    }

    func isOpen(_ draft: MailComposition, besides window: MailWindowState) -> Bool {
        writers.contains { $0.window !== window && $0.window?.keeps(draft) == true }
    }

    func noteReading(in window: MailWindowState) {
        readers.removeAll { $0.window == nil || $0.window === window }
        readers.append(Writer(window: window))
    }

    func putWritingAside(exceptFor staying: Set<UUID> = []) {
        for writer in writers { writer.window?.putAside(in: self, exceptFor: staying) }
    }

    func leave(_ place: MailboxSelection, for next: MailboxSelection = .allInboxes) {
        for reader in readers { reader.window?.leave(place, for: next, in: self) }
    }

    func leaveMissingFolders(of accountID: UUID) {
        for place in Set(readers.compactMap { $0.window?.mailbox }) where place.accountID == accountID && folder(place) == nil {
            leave(place)
        }
    }

    func setAccounts(_ entries: [(MailAccount, any MailAccountTransport)]) {
        let staying = Set(entries.map { $0.0.id })
        putWritingAside(exceptFor: staying)
        keepCursors(for: staying)
        endFileReads(keeping: staying)
        generation += 1
        let earlier = Dictionary(accounts.map { ($0.id, $0.needsSignIn) }, uniquingKeysWith: { $1 })
        accounts = entries.map(\.0)
        transports = Dictionary(entries.map { ($0.0.id, $0.1) }, uniquingKeysWith: { $1 })
        let reach = transports.mapValues { Reach(abilities: $0.abilities, readsAttachments: $0.readsAttachments) }
        if reach != self.reach { self.reach = reach }
        let kept = Set(accounts.map(\.id))
        inboxes = inboxes.filter { kept.contains($0.key) }
        promotions = promotions.filter { kept.contains($0.key) }
        promotionNextPages = promotionNextPages.filter { kept.contains($0.key) }
        promotionFailures = promotionFailures.filter { kept.contains($0.key) }
        splitInboxes.formIntersection(kept)
        let asBefore = Set(accounts.filter { earlier[$0.id] == .some($0.needsSignIn) }.map(\.id))
        failures = failures.filter { asBefore.contains($0.key) }
        folders = folders.filter { kept.contains($0.key) }
        unreadHeld = unreadHeld.filter { kept.contains($0.key) }
        unsubscribes = unsubscribes.filter { kept.contains($0.key) }
        folderLists = folderLists.filter { $0.key.accountID.map(kept.contains) ?? false }
        inboxNextPages = inboxNextPages.filter { kept.contains($0.key) }
        folderNextPages = folderNextPages.filter { $0.key.accountID.map(kept.contains) ?? false }
        listFailures = listFailures.filter { $0.key.accountID.map(kept.contains) ?? false }
        moreFailures = [:]
        moreInboxFailures = [:]
        stalledMore = []
        loadingFolders = []
        isLoading = false
        for key in openedOrder where !kept.contains(key.accountID) { opened[key] = nil }
        openedOrder.removeAll { !kept.contains($0.accountID) }
        undo.forgetAccounts(keeping: kept)
        recipientDirectory.forgetAccounts(keeping: kept)
        for (id, watch) in watches { watch.cancel(); watches[id] = nil }
        delayedWatches = []
        if isWatching { for (id, transport) in transports { watches[id] = watch(id, transport) } }
        merge()
        keepUnseen { kept.contains($0.accountID) }
        if !isShown, writing.waits(for: kept) { noteNewMail() }
    }

    func forgetAccount(_ accountID: UUID) {
        pruneCursors { $0 != accountID.uuidString }
        forgetRecentSearches(of: accountID)
        forgetFavorites(of: accountID)
        forgetPictureSenders(of: accountID)
        forgetSignature(of: accountID)
        recipientDirectory.forget(accountID: accountID)
        if transports[accountID] != nil {
            setAccounts(accounts.compactMap { account in
                guard account.id != accountID, let transport = transports[account.id] else { return nil }
                return (account, transport)
            })
        }
    }

    func account(_ id: UUID) -> MailAccount? { accounts.first { $0.id == id } }

    func availableDraftAgents() -> [MailAIDraftAgentChoice] {
        draftAgents?() ?? []
    }

    func accountForNewMail(in place: MailboxSelection) -> MailAccount? {
        place.accountID.flatMap(account) ?? accounts.first { $0.needsSignIn != true } ?? accounts.first
    }

    func folder(_ selection: MailboxSelection) -> MailFolder? {
        guard case let .folder(accountID, folderID) = selection else { return nil }
        return folderIndex[accountID]?.byID[folderID]
    }

    func folder(of accountID: UUID, role: MailFolderRole) -> MailFolder? {
        folderIndex[accountID]?.byRole[role]
    }

    var unreadInInboxes: Int {
        folders.values.reduce(0) { sum, list in sum + (list.first { $0.role == .inbox }?.unreadCount ?? 0) }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        endFileReads(keeping: enabled ? Set(accounts.map(\.id)) : [])
        if !enabled { forget() }
    }

    func keepUnseen(_ isUnseen: (MailThreadKey) -> Bool) {
        guard hasUnseenMail, !unseenThreads.isEmpty || accounts.isEmpty else { return }
        unseenThreads = unseenThreads.filter(isUnseen)
        if unseenThreads.isEmpty, !writing.waits(for: Set(accounts.map(\.id))) { hasUnseenMail = false }
    }

    func noteNewMail() {
        if !hasUnseenMail { hasUnseenMail = true }
    }

    func noteShown() {
        unseenThreads = []
        if hasUnseenMail { hasUnseenMail = false }
    }

    func forget() {
        stopWatching()
        lastChosen = nil
        setAccounts([])
        recipientDirectory.clear()
        unseenThreads = []
        hasUnseenMail = false
        memoryCursors = [:]
        defaults?.removeObject(forKey: MailboxPreference.cursorsKey)
    }

    func forgetEverything() {
        for writer in writers { writer.window?.forgetAccounts(keeping: []) }
        writing.forgetAccounts(except: [])
        forget()
        keepsFavorites = nil
        if !favorites.isEmpty { favorites = [] }
        forgetPictureSenders(except: [])
        forgetSignatures(except: [])
    }

    func summary(_ key: MailThreadKey) -> MailThreadSummary? {
        inboxes[key.accountID]?.first { $0.id == key } ?? promotions[key.accountID]?.first { $0.id == key }
    }

    func remember(_ thread: MailThread, for key: MailThreadKey) {
        opened[key] = thread
        openedOrder.removeAll { $0 == key }
        openedOrder.append(key)
        while openedOrder.count > Self.openedLimit { opened[openedOrder.removeFirst()] = nil }
        recipientDirectory.harvest(thread: thread)
    }

    func openedThread(_ key: MailThreadKey) -> MailThread? { opened[key] }

    static func isSignInRefusal(_ error: Error) -> Bool {
        if case OAuthAPISession.Failure.signInRequired = error { return true }
        return (error as? MailFailure)?.kind == .signInRequired
    }

    static func failure(_ error: Error) -> MailFailure {
        error as? MailFailure ?? MailFailure(kind: isSignInRefusal(error) ? .signInRequired : .unavailable,
                                             message: error.localizedDescription)
    }
}

struct MailMove: Equatable {
    let id = UUID()
    let from: MailThreadKey
    let to: MailThreadKey?
}
