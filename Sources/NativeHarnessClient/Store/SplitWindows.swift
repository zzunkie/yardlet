import Foundation
import Observation

@MainActor
@Observable
final class SplitWindows {
    private(set) var front: SplitStore
    private(set) var stores: [SplitStore]
    @ObservationIgnored var onFocusedSessionChange: (_ id: UUID?, _ isInFront: Bool) -> Void = { _, _ in }
    @ObservationIgnored var isSeen: @MainActor (_ windowID: UUID) -> Bool = { _ in true }
    @ObservationIgnored var showsHome: @MainActor (_ windowID: UUID) -> Bool = { _ in false }
    @ObservationIgnored var onUnseenUpdate: @MainActor (_ sessionID: UUID) -> Void = { _ in }
    @ObservationIgnored private let repository: any SplitRepository
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored private var leavesSaved = false
    @ObservationIgnored private var used: [UUID] = []
    @ObservationIgnored private var claimed: Set<UUID> = []
    @ObservationIgnored private var homeChecks: [UUID: @MainActor () -> Bool] = [:]
    @ObservationIgnored private var known: Set<UUID>?
    @ObservationIgnored private var hasOpenedSaved = false
    @ObservationIgnored private var hasOfferedSaved = false

    init(repository: any SplitRepository) {
        self.repository = repository
        let first = SplitStore(repository: repository)
        front = first
        stores = [first]
        leavesSaved = first.isUnread
        follow(first)
    }

    private func follow(_ splits: SplitStore) {
        splits.onFocusedSessionChange = { [weak self, weak splits] id in
            guard let self, let splits else { return }
            self.onFocusedSessionChange(id, splits === self.front)
        }
    }

    func adopt(selection: UUID?, knownSessionIDs: Set<UUID>, isFinal: Bool) {
        if isFinal {
            isRestored = true
            known = knownSessionIDs
        }
        for splits in stores {
            splits.adopt(selection: splits === front ? selection : nil, knownSessionIDs: knownSessionIDs, isFinal: isFinal)
        }
    }

    func restore(knownSessionIDs: Set<UUID>, fallbackSessionID: UUID?) {
        isRestored = true
        known = knownSessionIDs
        for splits in stores {
            splits.restore(knownSessionIDs: knownSessionIDs,
                           fallbackSessionID: splits === front ? fallbackSessionID : nil)
        }
    }

    func openSaved() {
        while hasSaved(stores.count + 1) {
            let splits = SplitStore(repository: repository.window(stores.count + 1))
            if splits.isUnread { leavesSaved = true }
            add(splits)
            if let known { splits.adopt(selection: nil, knownSessionIDs: known, isFinal: true) }
        }
    }

    private func hasSaved(_ number: Int) -> Bool {
        do { return try repository.window(number).load() != nil } catch { return true }
    }

    func open() -> SplitStore {
        let splits = SplitStore(repository: leavesSaved ? InMemorySplitRepository() : emptiedWindow())
        add(splits)
        if isRestored { splits.adopt(selection: nil, knownSessionIDs: [], isFinal: true) }
        splits.persistNow()
        use(splits)
        return splits
    }

    private func emptiedWindow() -> any SplitRepository {
        let number = stores.count + 1
        repository.window(number).remove()
        repository.window(number + 1).remove()
        return repository.window(number)
    }

    private func add(_ splits: SplitStore) {
        follow(splits)
        stores.append(splits)
    }

    func claim() -> SplitStore {
        if !hasOpenedSaved {
            hasOpenedSaved = true
            openSaved()
        }
        let splits = stores.first { !claimed.contains($0.id) } ?? open()
        claimed.insert(splits.id)
        return splits
    }

    func takeUnclaimedWindows() -> Int {
        guard !hasOfferedSaved else { return 0 }
        hasOfferedSaved = true
        return stores.filter { !claimed.contains($0.id) }.count
    }

    func release(_ splits: SplitStore) {
        claimed.remove(splits.id)
        homeChecks[splits.id] = nil
        close(splits)
    }

    func close(_ splits: SplitStore) {
        guard stores.count > 1, let index = stores.firstIndex(where: { $0 === splits }) else { return }
        stores.remove(at: index)
        splits.onFocusedSessionChange = nil
        splits.stopSaving()
        used.removeAll { $0 == splits.id }
        if !leavesSaved {
            for number in index..<stores.count { stores[number].save(to: repository.window(number + 1)) }
            repository.window(stores.count + 1).remove()
        }
        guard front === splits else { return }
        use(used.reversed().lazy.compactMap { id in self.stores.first { $0.id == id } }.first ?? stores[0])
    }

    func use(_ splits: SplitStore) {
        guard isOpen(splits) else { return }
        used.removeAll { $0 == splits.id }
        used.append(splits.id)
        guard splits !== front else { return }
        front = splits
        onFocusedSessionChange(splits.focusedSessionID, true)
    }

    func useWindow(showing sessionID: UUID) {
        guard !front.shows(sessionID), let splits = stores.first(where: { $0.shows(sessionID) }) else { return }
        use(splits)
    }

    func isOpen(_ splits: SplitStore) -> Bool { stores.contains { $0 === splits } }

    func number(of splits: SplitStore) -> Int? { stores.firstIndex { $0 === splits }.map { $0 + 1 } }

    func shown(in windowIDs: Set<UUID>) -> [SplitStore] {
        guard !windowIDs.isEmpty else { return [] }
        let own = stores.filter { windowIDs.contains($0.id) }
        return own.isEmpty ? [front] : own
    }

    func takes(_ sessionID: UUID, startedIn windowID: UUID?) -> Bool {
        guard let windowID, windowID != front.id else { return false }
        stores.first { $0.id == windowID }?.activate(.session(sessionID))
        return true
    }

    struct AskedPlace: Equatable {
        let windowID: UUID
        fileprivate let taskID: UUID?
        fileprivate let item: WindowItem
        fileprivate let paneID: UUID?

        @MainActor
        fileprivate init(_ splits: SplitStore) {
            windowID = splits.id
            taskID = splits.focusedSessionID
            item = splits.selection
            paneID = splits.activeSplit?.focusedPaneID
        }
    }

    var askedPlace: AskedPlace { AskedPlace(front) }

    func place(in windowID: UUID?) -> AskedPlace { AskedPlace(stores.first { $0.id == windowID } ?? front) }

    func stillShows(_ place: AskedPlace) -> Bool {
        guard let now = stores.first(where: { $0.id == place.windowID }).map(AskedPlace.init) else { return false }
        return place.taskID == nil ? now == place : now.taskID == place.taskID
    }

    func takes(_ sessionID: UUID, askedIn place: AskedPlace) -> Bool {
        !stillShows(place) || takes(sessionID, startedIn: place.windowID)
    }

    func neighbors(of sessionID: UUID) -> Set<UUID> {
        Set(stores.flatMap { $0.split(containing: sessionID)?.sessionIDs ?? [] })
    }

    var onScreenSessionIDs: [UUID] { sessionIDs(in: stores) }
    var seenSessionIDs: [UUID] { sessionIDs(in: stores.filter { isSeen($0.id) }) }

    private func sessionIDs(in windows: [SplitStore]) -> [UUID] {
        var seen: Set<UUID> = []
        return windows.flatMap { $0.activeSplit?.sessionIDs ?? [$0.focusedSessionID].compactMap(\.self) }
            .filter { seen.insert($0).inserted }
    }

    func reportsHome(in windowID: UUID, _ check: (@MainActor () -> Bool)?) { homeChecks[windowID] = check }

    func isShowingHome(_ windowID: UUID) -> Bool { homeChecks[windowID]?() ?? showsHome(windowID) }

    var showsHomeAnywhere: Bool { stores.contains { isShowingHome($0.id) } }

    func leave(_ sessionIDs: Set<UUID>) {
        for splits in stores {
            if sessionIDs.contains(where: { splits.shows($0) }) { splits.showNewTask() }
            for id in sessionIDs { splits.removeSession(id) }
        }
    }

    func removeSession(_ id: UUID) {
        for splits in stores { splits.removeSession(id) }
    }

    func removeRemoteHost(_ hostID: String) {
        for splits in stores { splits.removeRemoteHost(hostID) }
    }

    func shows(_ item: WindowItem) -> Bool {
        stores.contains { claimed.contains($0.id) && $0.selection == item }
    }

    func replace(_ old: WindowItem, with new: WindowItem?) {
        for splits in stores { splits.replace(old, with: new) }
    }

    func persistNow() {
        for splits in stores { splits.persistNow() }
    }
}
