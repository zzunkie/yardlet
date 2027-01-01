import Foundation
import Observation

struct SplitSnapshot: Codable, Equatable, Sendable {
    var version = 1
    var splits: [SplitGroup] = []
    var selection: WindowItem?
    var tabs: [WindowItem]?
    var pinnedTabs: [WindowItem]?
    var tabIDs: [UUID]?
    var visits: WindowVisitHistory?
    var savedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case version, splits, selection, tabs, pinnedTabs, tabIDs, visits, savedAt
    }

    init(version: Int = 1, splits: [SplitGroup] = [], selection: WindowItem? = nil, tabs: [WindowItem]? = nil,
         pinnedTabs: [WindowItem]? = nil, tabIDs: [UUID]? = nil, visits: WindowVisitHistory? = nil, savedAt: Date? = nil) {
        self.version = version
        self.splits = splits
        self.selection = selection
        self.tabs = tabs
        self.pinnedTabs = pinnedTabs
        self.tabIDs = tabIDs
        self.visits = visits
        self.savedAt = savedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        splits = try container.decodeIfPresent([SplitGroup].self, forKey: .splits) ?? []
        selection = try container.decodeIfPresent(WindowItem.self, forKey: .selection)
        tabs = try container.decodeIfPresent([WindowItem].self, forKey: .tabs)
        pinnedTabs = try container.decodeIfPresent([WindowItem].self, forKey: .pinnedTabs)
        tabIDs = try? container.decodeIfPresent([UUID].self, forKey: .tabIDs)
        visits = try? container.decodeIfPresent(WindowVisitHistory.self, forKey: .visits)
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt)
    }
}

@MainActor
protocol SplitRepository {
    func load() throws -> SplitSnapshot?
    func save(_ snapshot: SplitSnapshot)
    func window(_ number: Int) -> any SplitRepository
    func remove()
}

extension SplitRepository {
    func window(_ number: Int) -> any SplitRepository { number == 1 ? self : InMemorySplitRepository() }
    func remove() {}
}

@MainActor
final class InMemorySplitRepository: SplitRepository {
    var snapshot: SplitSnapshot?

    init(snapshot: SplitSnapshot? = nil) {
        self.snapshot = snapshot
    }

    func load() -> SplitSnapshot? { snapshot }
    func save(_ snapshot: SplitSnapshot) { self.snapshot = snapshot }
}

struct FileSplitRepository: SplitRepository {
    let fileURL: URL
    var legacyDeskFileURL: URL?

    static func live(
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> FileSplitRepository {
        let root = homeURL.appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
        return FileSplitRepository(
            fileURL: root.appending(path: "splits.json"),
            legacyDeskFileURL: root.appending(path: "desks.json")
        )
    }

    func load() throws -> SplitSnapshot? {
        StateFileWriter.shared.flush()
        guard !StateFile.exists(fileURL) else {
            return try StateFile.readUnlessHeld(fileURL) { data in
                let snapshot = try JSONDecoder().decode(SplitSnapshot.self, from: data)
                guard snapshot.version == 1 else { throw CocoaError(.coderReadCorrupt) }
                return snapshot
            }
        }
        guard let legacyDeskFileURL, let data = try? Data(contentsOf: legacyDeskFileURL) else { return nil }
        return LegacyDeskMigration.snapshot(fromDesksJSON: data)
    }

    func save(_ snapshot: SplitSnapshot) {
        StateFile.save(fileURL) { try JSONEncoder().encode(snapshot) }
    }

    func window(_ number: Int) -> any SplitRepository {
        guard number > 1 else { return self }
        let name = "\(fileURL.deletingPathExtension().lastPathComponent)-\(number).\(fileURL.pathExtension)"
        return FileSplitRepository(fileURL: fileURL.deletingLastPathComponent().appending(path: name))
    }

    func remove() {
        StateFile.save(fileURL) { nil }
    }
}

enum LegacyDeskMigration {
    private struct Snapshot: Decodable {
        var version: Int?
        var desks: [Desk]?
        var activeDeskID: UUID?
    }

    private struct Desk: Decodable {
        var id: UUID?
        var name: String?
        var panes: [Pane]?
        var focusedPaneID: UUID?
    }

    private struct Pane: Decodable {
        var id: UUID?
        var column: Int?
        var row: Int?
        var sessionID: UUID?
    }

    static func snapshot(fromDesksJSON data: Data) -> SplitSnapshot? {
        guard let legacy = try? JSONDecoder().decode(Snapshot.self, from: data),
              (legacy.version ?? 1) == 1 else { return nil }
        var splits: [SplitGroup] = []
        var selection: WindowItem = .home
        for desk in legacy.desks ?? [] {
            let panes = (desk.panes ?? []).map {
                (pane: SplitPane(id: $0.id ?? UUID(), sessionID: $0.sessionID), column: $0.column ?? 0, row: $0.row ?? 0)
            }
            let isActive = desk.id != nil && desk.id == legacy.activeDeskID
            if panes.count > 1, panes.contains(where: { $0.pane.sessionID != nil }) {
                let columns = Dictionary(grouping: panes, by: \.column)
                    .sorted { $0.key < $1.key }
                    .map { column -> SplitNode in
                        let stacked = column.value.sorted { $0.row < $1.row }.map { SplitNode.pane($0.pane) }
                        return stacked.count == 1
                            ? stacked[0]
                            : .branch(axis: .vertical, children: stacked,
                                      fractions: Array(repeating: 1, count: stacked.count))
                    }
                let root: SplitNode = columns.count == 1
                    ? columns[0]
                    : .branch(axis: .horizontal, children: columns,
                              fractions: Array(repeating: 1, count: columns.count))
                let split = SplitGroup(
                    customName: customName(desk.name),
                    root: root,
                    focusedPaneID: desk.focusedPaneID
                )
                guard split.isComplete else { continue }
                splits.append(split)
                if isActive { selection = .split(split.id) }
            } else if isActive {
                let focused = panes.first { $0.pane.id == desk.focusedPaneID } ?? panes.first
                selection = focused?.pane.sessionID.map(WindowItem.session) ?? .home
            }
        }
        return SplitSnapshot(splits: splits, selection: selection)
    }

    private static func customName(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let automatic = name.range(of: #"^(Workspace|워크스페이스) \d+$"#, options: .regularExpression) != nil
        return automatic ? nil : name
    }
}

struct WindowTabHistory: Equatable {
    var backItems: [WindowItem] = []
    var forwardItems: [WindowItem] = []

    mutating func noteVisit(from old: WindowItem) {
        backItems.append(old)
        if backItems.count > SplitStore.historyLimit { backItems.removeFirst(backItems.count - SplitStore.historyLimit) }
        forwardItems.removeAll()
    }

    mutating func step(forward: Bool, from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        while let item = forward ? forwardItems.popLast() : backItems.popLast() {
            guard isVisitable(item) else { continue }
            if forward { backItems.append(shown) } else { forwardItems.append(shown) }
            return item
        }
        return nil
    }
}

struct WindowTabSlot: Equatable {
    let id: UUID
    var item: WindowItem
    var isPinned = false
    var history = WindowTabHistory()

    init(id: UUID = UUID(), item: WindowItem, isPinned: Bool = false, history: WindowTabHistory = WindowTabHistory()) {
        self.id = id
        self.item = item
        self.isPinned = isPinned
        self.history = history
    }
}

struct ClosedWindowTab: Equatable {
    var slot: WindowTabSlot
    var index: Int

    static let limit = 20

    static func remember(_ closed: [ClosedWindowTab], in list: inout [ClosedWindowTab]) {
        let items = Set(closed.map(\.slot.item))
        list.removeAll { items.contains($0.slot.item) }
        list.append(contentsOf: closed)
        if list.count > limit { list.removeFirst(list.count - limit) }
    }
}

@MainActor
@Observable
final class SplitStore {
    private(set) var splits: [SplitGroup]
    private(set) var selection: WindowItem
    private(set) var slots: [WindowTabSlot]
    private var maximizedPaneID: UUID?
    nonisolated let id = UUID()

    @ObservationIgnored private var repository: any SplitRepository
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var publishedSessionID: UUID?
    @ObservationIgnored private var hasSavedSelection: Bool
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private(set) var isUnread = false
    @ObservationIgnored var onFocusedSessionChange: ((UUID?) -> Void)?
    @ObservationIgnored private var activeSlotID: UUID?
    @ObservationIgnored private var visitedSlotID: UUID?
    @ObservationIgnored private var isStepping = false
    @ObservationIgnored private var endedSplits: [UUID: WindowItem] = [:]
    @ObservationIgnored private var removedSessionIDs: Set<UUID> = []
    @ObservationIgnored private(set) var shownTaskRemovedAt: ContinuousClock.Instant?
    @ObservationIgnored private var removedRemoteHostIDs: Set<String> = []
    @ObservationIgnored private var removedRemoteTasks: Set<RemoteTaskRef> = []
    @ObservationIgnored private var closedTabs: [ClosedWindowTab] = []
    @ObservationIgnored private var visitedSelection: WindowItem
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let crossesTabs: Bool
    private var visits = WindowVisitHistory(limit: SplitStore.historyLimit)
    @ObservationIgnored private var recentSlotIDs: [UUID] = []
    @ObservationIgnored private var lastShown: [ShellSection: WindowItem] = [:]

    nonisolated static let historyLimit = 50

    static let relaunchWindow: TimeInterval = 5 * 60

    init(repository: any SplitRepository = InMemorySplitRepository(), now: @escaping () -> Date = Date.init,
         crossesTabs: Bool = NewDesign.shows(.windowPlaces)) {
        self.repository = repository
        self.now = now
        self.crossesTabs = crossesTabs
        let read = Result { try repository.load() ?? SplitSnapshot() }
        if case .failure = read { isUnread = true }
        let snapshot = (try? read.get()) ?? SplitSnapshot()
        splits = snapshot.splits.filter(\.isComplete)
        let saved = snapshot.selection ?? .home
        let isLater = snapshot.savedAt.map { now().timeIntervalSince($0) > Self.relaunchWindow } ?? false
        let showable = crossesTabs || saved == .home || saved.isTaskContent
        let shown: WindowItem = isLater || !showable ? .home : saved
        self.selection = shown
        visitedSelection = shown
        let pinned = Set(snapshot.pinnedTabs ?? [])
        let savedTabs = snapshot.tabs ?? [saved]
        let savedIDs = crossesTabs && snapshot.tabIDs?.count == savedTabs.count ? snapshot.tabIDs : nil
        let restored = savedTabs.indices.filter { savedTabs[$0] != .home }
            .map { WindowTabSlot(id: savedIDs?[$0] ?? UUID(), item: savedTabs[$0], isPinned: pinned.contains(savedTabs[$0])) }
        slots = restored
        let active = restored.first { $0.item == shown }?.id
        activeSlotID = active
        visitedSlotID = active
        hasSavedSelection = snapshot.selection != nil
        if savedIDs != nil, var saved = snapshot.visits {
            saved.limit = Self.historyLimit
            visits = saved
        }
        if crossesTabs, isLater, let tab = restored.first(where: { $0.item == saved })?.id {
            visits.noteVisit(from: WindowVisit(tab: tab, item: saved), to: WindowVisit(tab: nil, item: .home))
        }
        publishedSessionID = nil
        publishedSessionID = focusedSessionID
        reconcileTabs()
        noteShown()
    }

    var activeSplit: SplitGroup? {
        guard case let .split(id) = selection else { return nil }
        return splits.first { $0.id == id }
    }

    var focusedSessionID: UUID? {
        switch selection {
        case .home, .personalAgent, .remoteTask, .bot, .mail, .calendar, .notes: nil
        case let .session(id): id
        case .split: activeSplit?.focusedSessionID
        }
    }

    func shows(_ sessionID: UUID) -> Bool {
        focusedSessionID == sessionID || activeSplit?.pane(hosting: sessionID) != nil
    }

    var shownPersonalAgent: PersonalAgentIdentity? {
        switch selection {
        case let .personalAgent(agent): agent
        case .split: activeSplit?.agent
        case .home, .session, .remoteTask, .bot, .mail, .calendar, .notes: nil
        }
    }

    var shownRemoteTask: RemoteTaskRef? {
        switch selection {
        case let .remoteTask(remote): remote
        case .split: activeSplit?.focusedPane.remote
        case .home, .session, .personalAgent, .bot, .mail, .calendar, .notes: nil
        }
    }

    func split(holdingRemote remote: RemoteTaskRef) -> SplitGroup? {
        splits.first { $0.pane(hostingRemote: remote) != nil }
    }

    func split(holding agent: PersonalAgentIdentity) -> SplitGroup? {
        splits.first { $0.pane(hostingAgent: agent) != nil }
    }

    func split(containing sessionID: UUID) -> SplitGroup? {
        splits.first { $0.pane(hosting: sessionID) != nil }
    }

    var groupedSessionIDs: Set<UUID> {
        Set(splits.flatMap(\.sessionIDs))
    }

    var canSplit: Bool { selection.isTaskContent }
    var canClosePane: Bool { activeSplit != nil }

    var maximizedPane: SplitPane? {
        guard let split = activeSplit, let maximizedPaneID, maximizedPaneID == split.focusedPaneID,
              split.panes.count > 1 else { return nil }
        return split.focusedPane
    }

    func toggleMaximizedPane() {
        guard let split = activeSplit, split.panes.count > 1 else { return }
        maximizedPaneID = maximizedPane == nil ? split.focusedPaneID : nil
    }

    var tabs: [WindowItem] { slots.map(\.item) }
    var pinnedTabs: Set<WindowItem> { Set(slots.filter(\.isPinned).map(\.item)) }
    var showsTabStrip: Bool { showsTabStrip(isShowingTab: selection != .home) }
    var canCloseTab: Bool { canCloseTab(isShowingTab: selection != .home) }

    func showsTabStrip(isShowingTab: Bool) -> Bool { slots.count > (isShowingTab ? 1 : 0) }

    func canCloseTab(isShowingTab: Bool) -> Bool {
        isShowingTab && activeSlotID != nil && showsTabStrip(isShowingTab: true)
    }
    var canReopenClosedTab: Bool { closedTabs.contains { resolved($0.slot.item) != nil } }
    var canGoBack: Bool {
        if crossesTabs { return visits.canStep(forward: false, from: shownVisit) { place(of: $0) != nil } }
        return activeSlot?.history.backItems.contains(where: isVisitable) ?? false
    }

    var canGoForward: Bool {
        if crossesTabs { return visits.canStep(forward: true, from: shownVisit) { place(of: $0) != nil } }
        return activeSlot?.history.forwardItems.contains(where: isVisitable) ?? false
    }

    func isPinned(_ item: WindowItem) -> Bool {
        slots.contains { $0.item == item && $0.isPinned }
    }

    func canClose(_ item: WindowItem) -> Bool {
        slots.contains { $0.item == item && !$0.isPinned }
    }

    func canCloseTabs(toTheRightOf item: WindowItem) -> Bool {
        guard let index = tabs.firstIndex(of: item) else { return false }
        return slots[(index + 1)...].contains { !$0.isPinned }
    }

    func canCloseOtherTabs(than item: WindowItem) -> Bool {
        slots.contains { $0.item != item && !$0.isPinned }
    }

    private var activeSlot: WindowTabSlot? { slots.first { $0.id == activeSlotID } }
    private var activeSlotIndex: Int? { slots.firstIndex { $0.id == activeSlotID } }

    private func slotID(of item: WindowItem) -> UUID? { slots.first { $0.item == item }?.id }

    func adopt(selection fallback: UUID?, knownSessionIDs: Set<UUID>, isFinal: Bool) {
        defer { publishedSessionID = focusedSessionID }
        guard isFinal else { return }
        retain(knownSessionIDs)
        if !hasSavedSelection, let fallback, knownSessionIDs.contains(fallback) {
            selection = item(showing: fallback)
        }
        isReady = true
        reconcileTabs()
        visitedSelection = selection
        visitedSlotID = activeSlotID
        noteShown()
    }

    func restore(knownSessionIDs: Set<UUID>, fallbackSessionID: UUID?) {
        adopt(selection: fallbackSessionID, knownSessionIDs: knownSessionIDs, isFinal: true)
        schedulePersist()
        publishFocusedSession(force: true)
    }

    func activate(_ item: WindowItem) {
        activate(item, fillsEmptyPane: true)
    }

    private func activate(_ item: WindowItem, fillsEmptyPane: Bool) {
        if case let .session(id) = item { removedSessionIDs.remove(id) }
        switch item {
        case .home:
            selection = .home
        case let .session(id):
            if fillsEmptyPane, let split = activeSplit, split.focusedPane.isEmpty, self.split(containing: id) == nil {
                mutateSplit(split.id) { $0.place(id, in: $0.focusedPaneID) }
            } else {
                selection = self.item(showing: id)
                if case let .split(splitID) = selection, let pane = self.split(containing: id)?.pane(hosting: id) {
                    mutateSplit(splitID) { $0.focus(paneID: pane.id) }
                }
            }
        case let .split(id):
            guard splits.contains(where: { $0.id == id }) else { return }
            selection = .split(id)
        case let .personalAgent(agent):
            if fillsEmptyPane, let split = activeSplit, split.focusedPane.isEmpty, split.agent == nil, self.split(holding: agent) == nil {
                mutateSplit(split.id) { $0.place(agent: agent, in: $0.focusedPaneID) }
            } else {
                selection = self.item(showing: agent)
                if case let .split(splitID) = selection, let pane = self.split(holding: agent)?.pane(hostingAgent: agent) {
                    mutateSplit(splitID) { $0.focus(paneID: pane.id) }
                }
            }
        case let .remoteTask(remote):
            offerAgain(remote)
            if fillsEmptyPane, let split = activeSplit, split.focusedPane.isEmpty, self.split(holdingRemote: remote) == nil {
                mutateSplit(split.id) { $0.place(remote: remote, in: $0.focusedPaneID) }
            } else {
                selection = self.item(showing: remote)
                if case let .split(splitID) = selection, let pane = self.split(holdingRemote: remote)?.pane(hostingRemote: remote) {
                    mutateSplit(splitID) { $0.focus(paneID: pane.id) }
                }
            }
        case .bot, .mail, .calendar, .notes:
            selection = item
        }
        changed()
    }

    func focusSession(_ id: UUID?) {
        guard isReady, id != focusedSessionID else { return }
        guard let id else {
            selection = .home
            return changed()
        }
        activate(.session(id))
    }

    func showNewTask() {
        guard selection != .home else { return }
        selection = .home
        changed()
    }

    func newTab() {
        showNewTask()
    }

    func openInNewTab(_ item: WindowItem) {
        if case let .session(id) = item { removedSessionIDs.remove(id) }
        if case let .remoteTask(remote) = item { offerAgain(remote) }
        guard let target = resolved(item) else { return }
        guard target != .home else { return showNewTask() }
        if let existing = target.isSingletonInWindow ? slots.first(where: { $0.item == target })?.id : slotID(of: target) {
            activeSlotID = existing
        } else {
            let slot = WindowTabSlot(item: target)
            slots.insert(slot, at: activeSlotIndex.map { $0 + 1 } ?? slots.count)
            activeSlotID = slot.id
        }
        activate(item, fillsEmptyPane: false)
    }

    func selectTab(_ item: WindowItem) {
        guard item != .home else { return showNewTask() }
        guard let id = slotID(of: item), item != selection else { return }
        selection = item
        activeSlotID = id
        changed()
    }

    func selectTab(offset: Int, isShowingTab: Bool = true) {
        guard !tabs.isEmpty, offset != 0 else { return }
        guard isShowingTab, let active = activeSlotIndex else { return selectTab(offset > 0 ? tabs[0] : tabs[tabs.count - 1]) }
        let index = (active + offset % tabs.count + tabs.count) % tabs.count
        selectTab(tabs[index])
    }

    func closeTab(_ item: WindowItem? = nil) {
        let item = item ?? selection
        guard canClose(item), let index = tabs.firstIndex(of: item) else { return }
        close(where: { index == $0 })
    }

    func closeOtherTabs(than item: WindowItem? = nil) {
        let kept = item ?? selection
        guard let keptIndex = tabs.firstIndex(of: kept) else { return }
        close(where: { $0 != keptIndex }, selecting: kept)
    }

    func closeTabs(toTheRightOf item: WindowItem) {
        guard let index = tabs.firstIndex(of: item) else { return }
        close(where: { $0 > index }, selecting: item)
    }

    private func close(where shouldClose: (Int) -> Bool, selecting preferred: WindowItem? = nil) {
        let closing = slots.indices.filter { shouldClose($0) && !slots[$0].isPinned }
        guard !closing.isEmpty else { return }
        let activeIndex = activeSlotIndex
        ClosedWindowTab.remember(closing.map { ClosedWindowTab(slot: slots[$0], index: $0) }, in: &closedTabs)
        let removed = Set(closing)
        let remaining = slots.indices.filter { !removed.contains($0) }
        if let activeIndex, removed.contains(activeIndex) {
            if let next = preferred.flatMap({ item in remaining.first { slots[$0].item == item } })
                ?? remaining.first(where: { $0 > activeIndex }) ?? remaining.last(where: { $0 < activeIndex }) {
                activeSlotID = slots[next].id
                selection = slots[next].item
            } else {
                activeSlotID = nil
                selection = .home
            }
        }
        slots = remaining.map { slots[$0] }
        changed()
    }

    func moveTab(_ item: WindowItem, before: WindowItem?) {
        guard item != before, let from = tabs.firstIndex(of: item) else { return }
        var moved = slots
        let slot = moved.remove(at: from)
        moved.insert(slot, at: before.flatMap { target in moved.firstIndex { $0.item == target } } ?? moved.endIndex)
        moved = Self.pinnedFirst(moved)
        guard moved != slots else { return }
        slots = moved
        schedulePersist()
    }

    func togglePinTab(_ item: WindowItem) {
        guard let index = tabs.firstIndex(of: item) else { return }
        var slot = slots.remove(at: index)
        slot.isPinned.toggle()
        let pinnedCount = slots.filter(\.isPinned).count
        slots.insert(slot, at: pinnedCount)
        schedulePersist()
    }

    private static func pinnedFirst(_ slots: [WindowTabSlot]) -> [WindowTabSlot] {
        slots.filter(\.isPinned) + slots.filter { !$0.isPinned }
    }

    func openInOwnTab(_ sessionID: UUID, before: WindowItem?) {
        removedSessionIDs.remove(sessionID)
        detach(sessionID)
        let item = WindowItem.session(sessionID)
        var current: [WindowTabSlot] = []
        for var slot in slots {
            guard let shown = resolved(slot.item), !current.contains(where: { $0.item == shown }) else { continue }
            slot.item = shown
            current.append(slot)
        }
        var anchor = before.flatMap(resolved)
        if anchor == item, let index = current.firstIndex(where: { $0.item == item }) {
            anchor = current[(index + 1)...].first { $0.item != item }?.item
        }
        let moving = current.first { $0.item == item } ?? WindowTabSlot(item: item)
        current.removeAll { $0.item == item }
        current.insert(moving, at: anchor.flatMap { shown in current.firstIndex { $0.item == shown } } ?? current.endIndex)
        slots = Self.pinnedFirst(current)
        selection = item
        activeSlotID = moving.id
        changed()
    }

    func reopenClosedTab() {
        while let closed = closedTabs.popLast() {
            guard let target = resolved(closed.slot.item), target != .home else { continue }
            if let existing = slotID(of: target) {
                activeSlotID = existing
            } else {
                var slot = closed.slot
                slot.item = target
                let pinnedCount = slots.filter(\.isPinned).count
                let index = slot.isPinned ? min(closed.index, pinnedCount) : min(max(closed.index, pinnedCount), slots.count)
                slots.insert(slot, at: index)
                activeSlotID = slot.id
            }
            selection = target
            return changed()
        }
    }

    func goBack() { step(forward: false) }

    func goForward() { step(forward: true) }

    private func step(forward: Bool) {
        if crossesTabs { return stepAcrossTabs(forward: forward) }
        guard let index = activeSlotIndex else { return }
        var history = slots[index].history
        let target = history.step(forward: forward, from: selection, isVisitable: isVisitable).flatMap(resolved)
        slots[index].history = history
        guard let target else { return }
        isStepping = true
        activate(target, fillsEmptyPane: false)
    }

    private func isVisitable(_ item: WindowItem) -> Bool {
        guard let target = resolved(item), target != .home, target != selection else { return false }
        return !slots.contains { $0.id != activeSlotID && $0.item == target }
    }

    private var shownVisit: WindowVisit { WindowVisit(tab: activeSlotID, item: selection) }

    private func stepAcrossTabs(forward: Bool) {
        guard let visit = visits.step(forward: forward, from: shownVisit, isVisitable: { place(of: $0) != nil }),
              let target = place(of: visit) else { return }
        isStepping = true
        activeSlotID = target.tab
        activate(target.item, fillsEmptyPane: false)
    }

    private func place(of visit: WindowVisit) -> WindowVisit? {
        guard let item = resolved(visit.item) else { return nil }
        let target: WindowVisit
        if item == .home {
            target = WindowVisit(tab: nil, item: .home)
        } else if let showing = slotID(of: item) {
            target = WindowVisit(tab: showing, item: item)
        } else if let tab = visit.tab, slots.contains(where: { $0.id == tab }) {
            target = WindowVisit(tab: tab, item: item)
        } else {
            return nil
        }
        return target == shownVisit ? nil : target
    }

    private func recordVisit() {
        defer {
            visitedSelection = selection
            visitedSlotID = activeSlotID
            isStepping = false
        }
        if crossesTabs {
            guard isReady, !isStepping, visitedSlotID.map({ id in slots.contains { $0.id == id } }) ?? true else { return }
            return visits.noteVisit(from: WindowVisit(tab: visitedSlotID, item: visitedSelection), to: shownVisit)
        }
        guard isReady, !isStepping, selection != visitedSelection, activeSlotID == visitedSlotID,
              let index = activeSlotIndex else { return }
        slots[index].history.noteVisit(from: visitedSelection)
    }

    func split(_ direction: SplitDirection, placing sessionID: UUID? = nil, pinned: Bool = false) {
        switch selection {
        case .home, .bot, .mail, .calendar, .notes:
            return
        case let .session(current):
            guard sessionID != current else { return }
            detach(sessionID)
            var split = SplitGroup(isPinned: pinned, root: .pane(SplitPane(sessionID: current)))
            split.split(direction, placing: sessionID)
            splits.append(split)
            selection = .split(split.id)
        case let .personalAgent(agent):
            detach(sessionID)
            var split = SplitGroup(isPinned: pinned, root: .pane(SplitPane(agent: agent)))
            split.split(direction, placing: sessionID)
            splits.append(split)
            selection = .split(split.id)
        case let .remoteTask(remote):
            detach(sessionID)
            detachRemote(remote)
            var split = SplitGroup(isPinned: pinned, root: .pane(SplitPane(remote: remote)))
            split.split(direction, placing: sessionID)
            splits.append(split)
            selection = .split(split.id)
        case let .split(id):
            if let sessionID, let pane = activeSplit?.pane(hosting: sessionID) {
                mutateSplit(id) { $0.focus(paneID: pane.id) }
                return changed()
            }
            detach(sessionID, keeping: id)
            mutateSplit(id) { $0.split(direction, placing: sessionID) }
        }
        changed()
    }

    @discardableResult
    func openInSplitView(_ sessionID: UUID, pinned: Bool = false) -> Bool {
        switch selection {
        case .home, .bot, .mail, .calendar, .notes:
            return false
        case let .session(current) where current == sessionID:
            return false
        default:
            removedSessionIDs.remove(sessionID)
            split(.right, placing: sessionID, pinned: pinned)
            return true
        }
    }

    func place(_ sessionID: UUID, beside paneID: UUID?, direction: SplitDirection, pinned: Bool = false) {
        switch selection {
        case .home, .bot, .mail, .calendar, .notes:
            return
        case let .session(current):
            guard sessionID != current else { return }
            split(direction, placing: sessionID, pinned: pinned)
        case .personalAgent, .remoteTask:
            split(direction, placing: sessionID, pinned: pinned)
        case let .split(id):
            guard activeSplit?.pane(hosting: sessionID)?.id != paneID else { return }
            detach(sessionID, keeping: id)
            mutateSplit(id) { split in
                if let existing = split.pane(hosting: sessionID) { split.closePane(existing.id) }
                split.split(direction, from: paneID, placing: sessionID)
            }
            changed()
        }
    }

    @discardableResult
    func openRemoteInSplitView(_ remote: RemoteTaskRef) -> Bool {
        offerAgain(remote)
        let root: SplitPane
        switch selection {
        case .home, .bot, .mail, .calendar, .notes:
            return false
        case let .remoteTask(current):
            guard current != remote else { return false }
            root = SplitPane(remote: current)
        case let .session(current):
            root = SplitPane(sessionID: current)
        case let .personalAgent(agent):
            root = SplitPane(agent: agent)
        case let .split(id):
            if let pane = activeSplit?.pane(hostingRemote: remote) {
                mutateSplit(id) { $0.focus(paneID: pane.id) }
            } else {
                detachRemote(remote, keeping: id)
                mutateSplit(id) { $0.split(.right, remote: remote) }
            }
            changed()
            return true
        }
        detachRemote(remote)
        var split = SplitGroup(root: .pane(root))
        split.split(.right, remote: remote)
        splits.append(split)
        selection = .split(split.id)
        changed()
        return true
    }

    private func offerAgain(_ remote: RemoteTaskRef) {
        removedRemoteHostIDs.remove(remote.hostID)
        removedRemoteTasks.remove(remote)
    }

    func removeRemoteTask(_ remote: RemoteTaskRef) {
        removedRemoteTasks.insert(remote)
        if shownRemoteTask == remote { shownTaskRemovedAt = .now }
        if selection == .remoteTask(remote) { leaveActiveSlot() }
        for split in splits where split.pane(hostingRemote: remote) != nil {
            mutateSplit(split.id) { $0.removeRemote { $0 == remote } }
        }
        changed()
    }

    func removeRemoteHost(_ hostID: String) {
        removedRemoteHostIDs.insert(hostID)
        if selection.remoteTask?.hostID == hostID {
            let index = activeSlotIndex ?? slots.endIndex
            let staying = slots.indices.filter { slots[$0].item.remoteTask?.hostID != hostID }
            if let next = staying.first(where: { $0 > index }) ?? staying.last(where: { $0 < index }) {
                activeSlotID = slots[next].id
                selection = slots[next].item
            } else {
                selection = .home
            }
        }
        for split in splits where split.remoteTasks.contains(where: { $0.hostID == hostID }) {
            mutateSplit(split.id) { $0.removeRemote { $0.hostID == hostID } }
        }
        if selection.remoteTask?.hostID == hostID { selection = .home }
        closedTabs.removeAll { $0.slot.item.remoteTask?.hostID == hostID }
        changed()
    }

    @discardableResult
    func openPersonalAgentInSplitView(_ agent: PersonalAgentIdentity) -> Bool {
        switch selection {
        case .home, .personalAgent, .remoteTask, .bot, .mail, .calendar, .notes:
            return false
        case let .session(current):
            detachAgent(agent)
            var split = SplitGroup(root: .pane(SplitPane(sessionID: current)))
            split.split(.right, agent: agent)
            splits.append(split)
            selection = .split(split.id)
        case let .split(id):
            if let pane = activeSplit?.pane(hostingAgent: agent) {
                mutateSplit(id) { $0.focus(paneID: pane.id) }
                changed()
                return true
            }
            detachAgent(agent, keeping: id)
            if let held = activeSplit?.panes.first(where: { $0.agent != nil }) {
                mutateSplit(id) { $0.place(agent: agent, in: held.id) }
            } else {
                mutateSplit(id) { $0.split(.right, agent: agent) }
            }
        }
        changed()
        return true
    }

    func swap(_ sessionID: UUID, withPane paneID: UUID) {
        guard let split = activeSplit, let pane = split.pane(hosting: sessionID), pane.id != paneID else { return }
        mutateSplit(split.id) { $0.swap(pane.id, paneID) }
        changed()
    }

    func combine(_ sessionID: UUID, with targetSessionID: UUID, pinned: Bool = false) {
        guard sessionID != targetSessionID else { return }
        if let existing = split(containing: targetSessionID) {
            return add(sessionID, to: existing.id)
        }
        removedSessionIDs.remove(targetSessionID)
        detach(sessionID)
        var split = SplitGroup(isPinned: pinned, root: .pane(SplitPane(sessionID: targetSessionID)))
        split.split(.right, placing: sessionID)
        splits.append(split)
        selection = .split(split.id)
        changed()
    }

    func add(_ sessionID: UUID, to splitID: UUID) {
        guard splits.contains(where: { $0.id == splitID }),
              split(containing: sessionID)?.id != splitID else { return }
        detach(sessionID)
        mutateSplit(splitID) { $0.split(.right, placing: sessionID) }
        selection = .split(splitID)
        changed()
    }

    func closePane(_ paneID: UUID? = nil) {
        guard let split = activeSplit else { return }
        mutateSplit(split.id) { $0.closePane(paneID ?? $0.focusedPaneID) }
        changed()
    }

    func focusPane(_ id: UUID) {
        guard let split = activeSplit else { return }
        mutateSplit(split.id) { $0.focus(paneID: id) }
        changed()
    }

    func moveFocus(_ direction: PaneFocusDirection) {
        guard let split = activeSplit else { return }
        mutateSplit(split.id) { $0.moveFocus(direction) }
        changed()
    }

    func resize(at path: [Int], fractions: [Double]) {
        guard let split = activeSplit else { return }
        mutateSplit(split.id) { $0.resize(at: path, fractions: fractions) }
        schedulePersist()
    }

    func dissolve(_ splitID: UUID) {
        guard let index = splits.firstIndex(where: { $0.id == splitID }) else { return }
        let split = splits.remove(at: index)
        let remaining = split.remainingItem
        endedSplits[splitID] = remaining
        if selection == .split(splitID) {
            selection = remaining
        }
        changed()
    }

    func rename(_ splitID: UUID, to name: String?) {
        guard let index = splits.firstIndex(where: { $0.id == splitID }) else { return }
        splits[index].customName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if splits[index].customName?.isEmpty == true { splits[index].customName = nil }
        schedulePersist()
    }

    func togglePinned(_ splitID: UUID) {
        guard let index = splits.firstIndex(where: { $0.id == splitID }) else { return }
        splits[index].isPinned.toggle()
        schedulePersist()
    }

    func removeSession(_ id: UUID) {
        removedSessionIDs.insert(id)
        if focusedSessionID == id { shownTaskRemovedAt = .now }
        if selection == .session(id) { leaveActiveSlot() }
        for split in splits where split.pane(hosting: id) != nil {
            mutateSplit(split.id) { $0.removeSession(id) }
        }
        changed()
    }

    private func leaveActiveSlot() {
        guard let index = activeSlotIndex else { return }
        slots.remove(at: index)
        if slots.isEmpty {
            selection = .home
            activeSlotID = nil
        } else {
            let next = slots[min(index, slots.count - 1)]
            selection = next.item
            activeSlotID = next.id
        }
    }

    func retainSessions(_ known: Set<UUID>) {
        retain(known)
        changed()
    }

    func persistNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard !isUnread else { return }
        let pinned = slots.filter(\.isPinned).map(\.item)
        repository.save(SplitSnapshot(splits: splits, selection: selection, tabs: tabs,
                                      pinnedTabs: pinned.isEmpty ? nil : pinned,
                                      tabIDs: crossesTabs ? slots.map(\.id) : nil, visits: crossesTabs ? visits : nil,
                                      savedAt: now()))
    }

    func save(to repository: any SplitRepository) {
        self.repository = repository
        persistNow()
    }

    func stopSaving() {
        pendingSave?.cancel()
        pendingSave = nil
        repository = InMemorySplitRepository()
    }

    private func item(showing sessionID: UUID) -> WindowItem {
        split(containing: sessionID).map { .split($0.id) } ?? .session(sessionID)
    }

    private func item(showing agent: PersonalAgentIdentity) -> WindowItem {
        split(holding: agent).map { .split($0.id) } ?? .personalAgent(agent)
    }

    private func item(showing remote: RemoteTaskRef) -> WindowItem {
        split(holdingRemote: remote).map { .split($0.id) } ?? .remoteTask(remote)
    }

    private func detachRemote(_ remote: RemoteTaskRef, keeping keptSplitID: UUID? = nil) {
        guard let holder = split(holdingRemote: remote), holder.id != keptSplitID else { return }
        mutateSplit(holder.id) { $0.removeRemote { $0 == remote } }
    }

    private func detachAgent(_ agent: PersonalAgentIdentity, keeping keptSplitID: UUID? = nil) {
        guard let holder = split(holding: agent), holder.id != keptSplitID else { return }
        mutateSplit(holder.id) { $0.removeAgent(agent) }
    }

    private func detach(_ sessionID: UUID?, keeping keptSplitID: UUID? = nil) {
        guard let sessionID else { return }
        removedSessionIDs.remove(sessionID)
        guard let holder = split(containing: sessionID), holder.id != keptSplitID else { return }
        mutateSplit(holder.id) { $0.removeSession(sessionID) }
    }

    private func mutateSplit(_ id: UUID, _ body: (inout SplitGroup) -> Void) {
        guard let index = splits.firstIndex(where: { $0.id == id }) else { return }
        body(&splits[index])
        guard !splits[index].isComplete else { return }
        let ended = splits.remove(at: index)
        let remaining = ended.sessionIDs.first.map(WindowItem.session) ?? ended.agent.map(WindowItem.personalAgent)
            ?? ended.remoteTasks.first.map(WindowItem.remoteTask) ?? .home
        endedSplits[id] = remaining
        if selection == .split(id) {
            selection = remaining
        }
    }

    private func retain(_ known: Set<UUID>) {
        for case let .session(id) in tabs where !known.contains(id) { removedSessionIDs.insert(id) }
        for split in splits {
            mutateSplit(split.id) { $0.retainSessions(known) }
        }
        let kept: (WindowItem) -> WindowItem? = { [splits] item in
            switch item {
            case let .session(id): known.contains(id) ? item : nil
            case let .split(id): splits.contains { $0.id == id } ? item : nil
            default: item
            }
        }
        visits.rewrite(kept)
        lastShown = lastShown.compactMapValues(kept)
        switch selection {
        case let .session(id) where !known.contains(id):
            selection = .home
        case let .split(id) where !splits.contains(where: { $0.id == id }):
            selection = .home
        default:
            break
        }
    }

    private func changed() {
        if let maximizedPaneID, activeSplit?.focusedPaneID != maximizedPaneID || (activeSplit?.panes.count ?? 0) <= 1 {
            self.maximizedPaneID = nil
        }
        reconcileTabs()
        recordVisit()
        noteShown()
        schedulePersist()
        publishFocusedSession()
    }

    private func noteShown() {
        guard selection != .home else { return }
        lastShown[selection.section] = selection
        guard let activeSlotID else { return }
        recentSlotIDs.removeAll { $0 == activeSlotID }
        recentSlotIDs.append(activeSlotID)
    }

    func recentTab(in section: ShellSection) -> WindowItem? {
        let open = Dictionary(slots.map { ($0.id, $0.item) }, uniquingKeysWith: { first, _ in first })
        let recent = recentSlotIDs.reversed().compactMap { open[$0] }
        return (recent + slots.map(\.item)).first { $0.section == section && $0 != .home }
    }

    func lastItem(in section: ShellSection) -> WindowItem? { lastShown[section].flatMap(resolved) }

    func showSection(_ section: ShellSection, opening item: WindowItem? = nil, fallback: WindowItem) {
        if selection.section != section, let recent = recentTab(in: section) { selectTab(recent) }
        guard let target = item ?? (selection.section == section ? nil : lastItem(in: section) ?? fallback) else { return }
        if target == .home, slots.count == 1, let index = activeSlotIndex, !slots[index].isPinned {
            return closeTab(slots[index].item)
        }
        activate(target)
    }

    func openInSection(_ item: WindowItem) {
        if case let .split(id) = item, !splits.contains(where: { $0.id == id }) { return }
        let isAway = selection == .home ? item.section != .tasks : selection.section != item.section
        if item != .home, isAway, let recent = recentTab(in: item.section) {
            activeSlotID = slotID(of: recent)
        }
        activate(item)
    }

    func keepPlaces(where isKept: (WindowItem) -> Bool) {
        rewritePlaces { $0 == .home || $0.isTaskContent || isKept($0) ? $0 : nil }
    }

    func forgetMail(of accounts: Set<UUID>) {
        rewritePlaces { item in
            guard case let .mail(thread?) = item, accounts.contains(thread.accountID) else { return item }
            return .mail(nil)
        }
    }

    private func rewritePlaces(_ transform: (WindowItem) -> WindowItem?) {
        let visited: [WindowItem] = (visits.back + visits.forward).map(\.item)
        let open: [WindowItem] = tabs + closedTabs.map(\.slot.item) + Array(lastShown.values)
        guard (open + visited).contains(where: { transform($0) != $0 }) else { return }
        let left = activeSlotIndex.map { slots[$0] }
        visits.rewrite(transform)
        lastShown = lastShown.compactMapValues(transform)
        closedTabs.removeAll { transform($0.slot.item) != $0.slot.item }
        slots = slots.compactMap { slot in
            guard let item = transform(slot.item) else { return nil }
            var slot = slot
            slot.item = item
            return slot
        }
        if let shown = transform(selection) {
            selection = shown
        } else if let recent = recentTab(in: .tasks) {
            selection = recent
            activeSlotID = slotID(of: recent)
        } else if var left, let last = lastItem(in: .tasks) {
            left.item = last
            left.isPinned = false
            slots.append(left)
            selection = last
        } else {
            selection = .home
            activeSlotID = nil
        }
        reconcileTabs()
        visitedSelection = selection
        visitedSlotID = activeSlotID
        noteShown()
        schedulePersist()
        publishFocusedSession()
    }

    func replace(_ old: WindowItem, with new: WindowItem?) {
        guard old != new else { return }
        let swap: (WindowItem) -> WindowItem? = { $0 == old ? new : $0 }
        visits.rewrite(swap)
        lastShown = lastShown.compactMapValues(swap)
        closedTabs.removeAll { $0.slot.item == old }
        guard let index = slots.firstIndex(where: { $0.item == old }) else { return schedulePersist() }
        if let new {
            slots[index].item = new
            if selection == old { selection = new }
        } else if selection == old {
            leaveActiveSlot()
        } else {
            slots.remove(at: index)
        }
        reconcileTabs()
        visitedSelection = selection
        visitedSlotID = activeSlotID
        noteShown()
        schedulePersist()
        publishFocusedSession()
    }

    private func resolved(_ item: WindowItem) -> WindowItem? {
        switch item {
        case .home:
            return .home
        case let .session(id):
            return removedSessionIDs.contains(id) ? nil : self.item(showing: id)
        case let .split(id):
            if splits.contains(where: { $0.id == id }) { return item }
            return endedSplits[id].flatMap { $0 == item ? nil : resolved($0) }
        case let .personalAgent(agent):
            return self.item(showing: agent)
        case let .remoteTask(remote):
            return removedRemoteHostIDs.contains(remote.hostID) || removedRemoteTasks.contains(remote) ? nil : self.item(showing: remote)
        case .bot, .mail, .calendar, .notes:
            return crossesTabs ? item : .home
        }
    }

    private func reconcileTabs() {
        defer { endedSplits.removeAll() }
        var working = slots
        let isHome = selection == .home
        let activeIndex = isHome ? nil : working.firstIndex { $0.id == activeSlotID }
        var items: [WindowItem?] = working.map { resolved($0.item).flatMap { $0 == .home ? nil : $0 } }
        if !isHome, !items.contains(selection) {
            if let activeIndex {
                items[activeIndex] = selection
            } else {
                working.append(WindowTabSlot(item: selection))
                items.append(selection)
            }
        }
        var seen: Set<WindowItem> = [selection]
        let keptActive = activeIndex.flatMap { items[$0] == selection ? $0 : nil } ?? items.firstIndex { $0 == selection }
        var result: [WindowTabSlot] = []
        for (index, item) in items.enumerated() {
            guard let item else { continue }
            var slot = working[index]
            slot.item = item
            if item == selection {
                if index == keptActive { result.append(slot) }
            } else if seen.insert(item).inserted {
                result.append(slot)
            }
        }
        result = Self.pinnedFirst(result)
        if result != slots { slots = result }
        activeSlotID = isHome ? nil : result.first { $0.item == selection }?.id
    }

    private func publishFocusedSession(force: Bool = false) {
        let id = focusedSessionID
        guard force || id != publishedSessionID else { return }
        publishedSessionID = id
        onFocusedSessionChange?(id)
    }

    private func schedulePersist() {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.persistNow()
        }
    }
}
