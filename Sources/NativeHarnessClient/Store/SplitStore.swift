import Foundation
import Observation

struct SplitSnapshot: Codable, Equatable, Sendable {
    var version = 1
    var splits: [SplitGroup] = []
    var selection: WindowItem?
    var tabs: [WindowItem]?
    var savedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case version, splits, selection, tabs, savedAt
    }

    init(version: Int = 1, splits: [SplitGroup] = [], selection: WindowItem? = nil, tabs: [WindowItem]? = nil,
         savedAt: Date? = nil) {
        self.version = version
        self.splits = splits
        self.selection = selection
        self.tabs = tabs
        self.savedAt = savedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        splits = try container.decodeIfPresent([SplitGroup].self, forKey: .splits) ?? []
        selection = try container.decodeIfPresent(WindowItem.self, forKey: .selection)
        tabs = try container.decodeIfPresent([WindowItem].self, forKey: .tabs)
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt)
    }
}

@MainActor
protocol SplitRepository {
    func load() -> SplitSnapshot?
    func save(_ snapshot: SplitSnapshot)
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

    func load() -> SplitSnapshot? {
        do {
            let saved = try StateFile.read(fileURL) { data in
                let snapshot = try JSONDecoder().decode(SplitSnapshot.self, from: data)
                guard snapshot.version == 1 else { throw CocoaError(.coderReadCorrupt) }
                return snapshot
            }
            if let saved { return saved }
        } catch {
            return nil
        }
        guard let legacyDeskFileURL, let data = try? Data(contentsOf: legacyDeskFileURL) else { return nil }
        return LegacyDeskMigration.snapshot(fromDesksJSON: data)
    }

    func save(_ snapshot: SplitSnapshot) {
        StateFile.save(fileURL) { try JSONEncoder().encode(snapshot) }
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

@MainActor
@Observable
final class SplitStore {
    private(set) var splits: [SplitGroup]
    private(set) var selection: WindowItem
    private(set) var tabs: [WindowItem]
    private var maximizedPaneID: UUID?

    @ObservationIgnored private let repository: any SplitRepository
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var publishedSessionID: UUID?
    @ObservationIgnored private var hasSavedSelection: Bool
    @ObservationIgnored private var isReady = false
    @ObservationIgnored var onFocusedSessionChange: ((UUID?) -> Void)?
    @ObservationIgnored private var tabbedSelection: WindowItem
    @ObservationIgnored private var endedSplits: [UUID: WindowItem] = [:]
    @ObservationIgnored private var removedSessionIDs: Set<UUID> = []
    @ObservationIgnored private var closedTabs: [WindowItem] = []
    private var backItems: [WindowItem] = []
    private var forwardItems: [WindowItem] = []
    @ObservationIgnored private var visitedSelection: WindowItem
    @ObservationIgnored private let now: () -> Date

    static let historyLimit = 50

    static let relaunchWindow: TimeInterval = 5 * 60

    init(repository: any SplitRepository = InMemorySplitRepository(), now: @escaping () -> Date = Date.init) {
        self.repository = repository
        self.now = now
        let snapshot = repository.load() ?? SplitSnapshot()
        splits = snapshot.splits.filter(\.isComplete)
        let saved = snapshot.selection ?? .home
        let isLater = snapshot.savedAt.map { now().timeIntervalSince($0) > Self.relaunchWindow } ?? false
        let shown: WindowItem = isLater ? .home : saved
        self.selection = shown
        visitedSelection = shown
        tabs = snapshot.tabs ?? [saved]
        tabbedSelection = saved
        hasSavedSelection = snapshot.selection != nil
        publishedSessionID = nil
        publishedSessionID = focusedSessionID
        reconcileTabs()
    }

    var activeSplit: SplitGroup? {
        guard case let .split(id) = selection else { return nil }
        return splits.first { $0.id == id }
    }

    var focusedSessionID: UUID? {
        switch selection {
        case .home: nil
        case let .session(id): id
        case .split: activeSplit?.focusedSessionID
        }
    }

    func split(containing sessionID: UUID) -> SplitGroup? {
        splits.first { $0.pane(hosting: sessionID) != nil }
    }

    var groupedSessionIDs: Set<UUID> {
        Set(splits.flatMap(\.sessionIDs))
    }

    var canSplit: Bool { selection != .home }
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

    var activeTabIndex: Int { tabs.firstIndex(of: selection) ?? 0 }
    var canCloseTab: Bool { tabs.count > 1 }
    var canReopenClosedTab: Bool { closedTabs.contains { resolved($0) != nil } }
    var canGoBack: Bool { backItems.contains(where: isVisitable) }
    var canGoForward: Bool { forwardItems.contains(where: isVisitable) }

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
            if fillsEmptyPane, let split = activeSplit, split.focusedSessionID == nil, self.split(containing: id) == nil {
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
        openInNewTab(.home)
    }

    func openInNewTab(_ item: WindowItem) {
        if case let .session(id) = item { removedSessionIDs.remove(id) }
        guard let target = resolved(item) else { return }
        if !tabs.contains(target) {
            tabs.insert(target, at: activeTabIndex + 1)
        }
        tabbedSelection = target
        activate(item, fillsEmptyPane: false)
    }

    func selectTab(_ item: WindowItem) {
        guard tabs.contains(item), item != selection else { return }
        selection = item
        tabbedSelection = item
        changed()
    }

    func selectTab(offset: Int) {
        guard tabs.count > 1 else { return }
        let index = (activeTabIndex + offset % tabs.count + tabs.count) % tabs.count
        selectTab(tabs[index])
    }

    func closeTab(_ item: WindowItem? = nil) {
        let item = item ?? selection
        guard tabs.count > 1, let index = tabs.firstIndex(of: item) else { return }
        tabs.remove(at: index)
        closedTabs.removeAll { $0 == item }
        closedTabs.append(item)
        if closedTabs.count > 20 { closedTabs.removeFirst() }
        if item == selection {
            selection = tabs[min(index, tabs.count - 1)]
            tabbedSelection = selection
        }
        changed()
    }

    func closeOtherTabs(than item: WindowItem? = nil) {
        let kept = item ?? selection
        guard tabs.contains(kept) else { return }
        for other in tabs where other != kept {
            closedTabs.removeAll { $0 == other }
            closedTabs.append(other)
        }
        if closedTabs.count > 20 { closedTabs.removeFirst(closedTabs.count - 20) }
        tabs = [kept]
        selection = kept
        tabbedSelection = kept
        changed()
    }

    func moveTab(_ item: WindowItem, before: WindowItem?) {
        guard item != before, let from = tabs.firstIndex(of: item) else { return }
        var moved = tabs
        moved.remove(at: from)
        moved.insert(item, at: before.flatMap { moved.firstIndex(of: $0) } ?? moved.endIndex)
        guard moved != tabs else { return }
        tabs = moved
        schedulePersist()
    }

    func openInOwnTab(_ sessionID: UUID, before: WindowItem?) {
        removedSessionIDs.remove(sessionID)
        detach(sessionID)
        let item = WindowItem.session(sessionID)
        let current = tabs.compactMap(resolved)
        var anchor = before.flatMap(resolved)
        if anchor == item, let index = current.firstIndex(of: item) {
            anchor = current[(index + 1)...].first { $0 != item }
        }
        var items: [WindowItem] = []
        for tab in current where tab != item && !items.contains(tab) { items.append(tab) }
        items.insert(item, at: anchor.flatMap { items.firstIndex(of: $0) } ?? items.endIndex)
        tabs = items
        selection = item
        tabbedSelection = item
        changed()
    }

    func reopenClosedTab() {
        while let item = closedTabs.popLast() {
            guard let target = resolved(item) else { continue }
            if !tabs.contains(target) { tabs.insert(target, at: activeTabIndex + 1) }
            selection = target
            tabbedSelection = target
            return changed()
        }
    }

    func goBack() {
        guard let target = popVisitable(\.backItems) else { return }
        forwardItems.append(selection)
        show(visited: target)
    }

    func goForward() {
        guard let target = popVisitable(\.forwardItems) else { return }
        backItems.append(selection)
        show(visited: target)
    }

    private func popVisitable(_ list: ReferenceWritableKeyPath<SplitStore, [WindowItem]>) -> WindowItem? {
        while let item = self[keyPath: list].popLast() {
            if isVisitable(item), let target = resolved(item) { return target }
        }
        return nil
    }

    private func show(visited target: WindowItem) {
        visitedSelection = target
        activate(target, fillsEmptyPane: false)
    }

    private func isVisitable(_ item: WindowItem) -> Bool {
        resolved(item).map { $0 != selection } ?? false
    }

    private func recordVisit() {
        defer { visitedSelection = selection }
        guard isReady, selection != visitedSelection else { return }
        backItems.append(visitedSelection)
        if backItems.count > Self.historyLimit { backItems.removeFirst() }
        forwardItems.removeAll()
    }

    func split(_ direction: SplitDirection, placing sessionID: UUID? = nil, pinned: Bool = false) {
        switch selection {
        case .home:
            return
        case let .session(current):
            guard sessionID != current else { return }
            detach(sessionID)
            var split = SplitGroup(isPinned: pinned, root: .pane(SplitPane(sessionID: current)))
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
        case .home:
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
        case .home:
            return
        case let .session(current):
            guard sessionID != current else { return }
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
        let remaining = (split.focusedSessionID ?? split.sessionIDs.first).map(WindowItem.session) ?? .home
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
        if selection == .session(id), let index = tabs.firstIndex(of: selection), tabs.count > 1 {
            tabs.remove(at: index)
            selection = tabs[min(index, tabs.count - 1)]
            tabbedSelection = selection
        }
        for split in splits where split.pane(hosting: id) != nil {
            mutateSplit(split.id) { $0.removeSession(id) }
        }
        changed()
    }

    func retainSessions(_ known: Set<UUID>) {
        retain(known)
        changed()
    }

    func persistNow() {
        pendingSave?.cancel()
        pendingSave = nil
        repository.save(SplitSnapshot(splits: splits, selection: selection, tabs: tabs, savedAt: now()))
    }

    private func item(showing sessionID: UUID) -> WindowItem {
        split(containing: sessionID).map { .split($0.id) } ?? .session(sessionID)
    }

    private func detach(_ sessionID: UUID?, keeping keptSplitID: UUID? = nil) {
        guard let sessionID, let holder = split(containing: sessionID), holder.id != keptSplitID else { return }
        mutateSplit(holder.id) { $0.removeSession(sessionID) }
    }

    private func mutateSplit(_ id: UUID, _ body: (inout SplitGroup) -> Void) {
        guard let index = splits.firstIndex(where: { $0.id == id }) else { return }
        body(&splits[index])
        guard !splits[index].isComplete else { return }
        let ended = splits.remove(at: index)
        let remaining = ended.sessionIDs.first.map(WindowItem.session) ?? .home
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
        recordVisit()
        reconcileTabs()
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
        }
    }

    private func reconcileTabs() {
        let activeIndex = tabs.firstIndex(of: tabbedSelection)
        var items: [WindowItem?] = tabs.map(resolved)
        if !items.contains(selection) {
            if let activeIndex { items[activeIndex] = selection } else { items.append(selection) }
        }
        var seen: Set<WindowItem> = [selection]
        let keptActive = activeIndex.flatMap { items[$0] == selection ? $0 : nil } ?? items.firstIndex { $0 == selection }
        var result: [WindowItem] = []
        for (index, item) in items.enumerated() {
            guard let item else { continue }
            if item == selection {
                if index == keptActive { result.append(item) }
            } else if seen.insert(item).inserted {
                result.append(item)
            }
        }
        tabs = result.isEmpty ? [selection] : result
        tabbedSelection = selection
        endedSplits.removeAll()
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
