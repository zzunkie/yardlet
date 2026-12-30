import Foundation
import Observation

struct SidebarRow: Identifiable, Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case session(SessionRecord)
        case split(SplitGroup, members: [SessionRecord])
    }

    let content: Content
    var children: [SidebarRow] = []
    var hiddenChildren: [SessionRecord] = []
    var familyPlace: SidebarFamilyPlace?
    var project: SidebarRowProject?

    var isNestedChild: Bool { familyPlace != nil }

    func listed(from project: SidebarRowProject) -> SidebarRow {
        var row = self
        row.project = project
        row.children = children.map { $0.listed(from: project) }
        return row
    }

    var id: WindowItem {
        switch content {
        case let .session(session): .session(session.id)
        case let .split(split, _): .split(split.id)
        }
    }

    var isPinned: Bool {
        switch content {
        case let .session(session): session.isPinned
        case let .split(split, _): split.isPinned
        }
    }

    var sortDate: Date {
        let own: Date
        switch content {
        case let .session(session): own = session.updatedAt
        case let .split(_, members): own = members.map(\.updatedAt).max() ?? .distantPast
        }
        return ([own] + children.map(\.sortDate) + hiddenChildren.map(\.updatedAt)).max() ?? own
    }

    var hasFamily: Bool { !children.isEmpty || !hiddenChildren.isEmpty }

    var rowsWithChildren: [SidebarRow] { [self] + children }

    var familySessions: [SessionRecord] { sessions + nestedSessions }

    var nestedSessions: [SessionRecord] { children.flatMap(\.sessions) + hiddenChildren }

    var sessions: [SessionRecord] {
        switch content {
        case let .session(session): [session]
        case let .split(_, members): members
        }
    }

    var title: String {
        switch content {
        case let .session(session): session.title
        case let .split(split, members):
            split.customName ?? members.map(\.title).joined(separator: " + ")
        }
    }

    func shows(_ item: WindowItem) -> Bool {
        if id == item { return true }
        guard case let .session(sessionID) = item else { return false }
        return sessions.contains { $0.id == sessionID }
    }

    func familyShows(_ item: WindowItem) -> Bool {
        if shows(item) || children.contains(where: { $0.shows(item) }) { return true }
        guard case let .session(sessionID) = item else { return false }
        return hiddenChildren.contains { $0.id == sessionID }
    }
}

struct SidebarFamilyPlace: Hashable, Sendable {
    var depth: Int
    var continuingLevels: Set<Int> = []
    var parentID: UUID?
}

enum SidebarRowProject: Hashable, Sendable {
    case project(URL)
    case chats
}

enum SidebarGrouping: String, CaseIterable, Sendable {
    case project
    case state

    static let defaultsKey = "YardletSidebarGrouping"

    var title: String {
        switch self {
        case .project: L10n.string("Project")
        case .state: L10n.string("State")
        }
    }
}

struct SidebarListedPlace: Equatable, Sendable {
    let title: String
    let subtitle: String
    let projectName: String?
}

struct SidebarStateSection: Identifiable, Hashable, Sendable {
    let state: TaskAttentionState
    let rows: [SidebarRow]
    let allRows: [SidebarRow]
    var isCollapsed = false

    var id: TaskAttentionState { state }
    var disclosureKey: String { Self.disclosureKey(for: state) }

    var hiddenRowCount: Int { isCollapsed ? 0 : allRows.count - rows.count }

    static let order: [TaskAttentionState] = [.waiting, .active, .unread, .idle]

    static func disclosureKey(for state: TaskAttentionState) -> String {
        switch state {
        case .waiting: "state:waiting"
        case .active: "state:working"
        case .unread: "state:unread"
        case .idle: "state:idle"
        }
    }

    var title: String {
        switch state {
        case .waiting: L10n.string("Needs input")
        case .active: L10n.string("Working")
        case .unread: L10n.string("Unread")
        case .idle: L10n.string("Idle")
        }
    }
}

struct SidebarSection: Identifiable, Hashable, Sendable {
    let group: WorkspaceGroup
    let rows: [SidebarRow]
    var allRows: [SidebarRow]
    var isCollapsed = false
    var disclosureKey: String

    init(group: WorkspaceGroup, rows: [SidebarRow], allRows: [SidebarRow]? = nil, isCollapsed: Bool = false,
         disclosureKey: String? = nil) {
        self.group = group
        self.rows = rows
        self.allRows = allRows ?? rows
        self.isCollapsed = isCollapsed
        self.disclosureKey = disclosureKey ?? SidebarProjection.disclosureKey(for: group)
    }

    var id: URL { group.id }

    var hiddenRowCount: Int { isCollapsed ? 0 : allRows.count - rows.count }

    var showsEmptyState: Bool { !isCollapsed && allRows.isEmpty && group.sessions.isEmpty }
}

struct SidebarChats: Hashable, Sendable {
    let rows: [SidebarRow]
    let allRows: [SidebarRow]

    static let disclosureKey = "chats"

    var hiddenRowCount: Int { allRows.count - rows.count }
}

struct SidebarDisclosure: Equatable, Sendable {
    var collapsedKeys: Set<String> = []
    var revealedPages: [String: Int] = [:]
    var rowLimit: Int?
    var searchLimit: Int?

    static let codexRowLimit = 5
    static let pageSize = 10
    static let foundRowLimit = 50

    static func searchKey(_ key: String) -> String { "search:" + key }

    func limit(for key: String, isFiltering: Bool = false) -> Int? {
        guard isFiltering else { return rowLimit.map { $0 + Self.pageSize * (revealedPages[key] ?? 0) } }
        return searchLimit.map { $0 * (1 + (revealedPages[Self.searchKey(key)] ?? 0)) }
    }
}

enum SidebarProjection {
    struct Layout: Equatable, Sendable {
        var pinned: [SidebarRow] = []
        var chats: SidebarChats?
        var sections: [SidebarSection] = []
        var states: [SidebarStateSection] = []

        var rows: [SidebarRow] {
            (pinned + (chats?.rows ?? []) + sections.flatMap(\.rows) + states.flatMap(\.rows))
                .flatMap(\.rowsWithChildren)
        }

        static func list(_ rows: [SidebarRow]) -> Layout { Layout(pinned: rows) }

        var pinnedSessionIDs: Set<UUID> {
            Set(pinned.flatMap(\.rowsWithChildren).flatMap(\.sessions).map(\.id))
        }

        var nestingParents: [UUID: UUID] {
            var parents: [UUID: UUID] = [:]
            for row in pinned + (chats?.allRows ?? []) + sections.flatMap(\.allRows) + states.flatMap(\.allRows) {
                guard case let .session(top) = row.content else { continue }
                var latest = [top.id]
                for child in row.children {
                    guard case let .session(task) = child.content, let depth = child.familyPlace?.depth,
                          depth >= 1, depth <= latest.count else { continue }
                    parents[task.id] = latest[depth - 1]
                    latest = Array(latest.prefix(depth)) + [task.id]
                }
            }
            return parents
        }
    }

    static func layout(
        visibleGroups: [WorkspaceGroup],
        allGroups: [WorkspaceGroup],
        chats visibleChats: [SessionRecord] = [],
        allChats: [SessionRecord]? = nil,
        splits: [SplitGroup],
        isFiltering: Bool,
        disclosure: SidebarDisclosure = SidebarDisclosure(),
        selection: WindowItem? = nil,
        waiting: Set<UUID> = [],
        archivedParents: [UUID: UUID] = [:],
        state: ((SessionRecord) -> TaskAttentionState)? = nil
    ) -> Layout {
        var keptInFamilies = waiting
        if case let .session(id)? = selection { keptInFamilies.insert(id) }
        func nested(_ rows: [SidebarRow]) -> [SidebarRow] {
            nest(rows, collapsedKeys: isFiltering ? [] : disclosure.collapsedKeys, keepingShown: keptInFamilies,
                 archivedParents: archivedParents)
        }
        let allChats = allChats ?? visibleChats
        let sessionsByID = Dictionary(
            (allGroups.flatMap(\.sessions) + allChats).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let groupKeyBySessionID = Dictionary(
            allGroups.flatMap { group in
                let key = group.workspaceURL.standardizedFileURL
                return group.sessions.map { ($0.id, key) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        let chatIDs = Set(allChats.map(\.id))
        let visibleIDs = Set((visibleGroups.flatMap(\.sessions) + visibleChats).map(\.id))
        var grouped = Set<UUID>()
        var splitRowsByGroup: [URL: [SidebarRow]] = [:]
        var chatSplitRows: [SidebarRow] = []
        var pinned: [SidebarRow] = []

        for split in splits {
            let members = split.sessionIDs.compactMap { sessionsByID[$0] }
            guard !members.isEmpty else { continue }
            grouped.formUnion(members.map(\.id))
            guard !isFiltering || members.contains(where: { visibleIDs.contains($0.id) }) else { continue }
            let row = SidebarRow(content: .split(split, members: members))
            if split.isPinned {
                pinned.append(row)
            } else {
                let anchor = split.anchorSessionID.flatMap { sessionsByID[$0] } ?? members[0]
                if chatIDs.contains(anchor.id) {
                    chatSplitRows.append(row)
                } else {
                    let key = groupKeyBySessionID[anchor.id] ?? anchor.workspaceURL.standardizedFileURL
                    splitRowsByGroup[key, default: []].append(row)
                }
            }
        }

        let chatRows = visibleChats.filter { !grouped.contains($0.id) }.map { SidebarRow(content: .session($0)) }
        pinned += chatRows.filter(\.isPinned)
        let chatList = nested(chatRows.filter { !$0.isPinned } + chatSplitRows)
        var listedRows = state == nil ? [] : chatList.map { $0.listed(from: .chats) }
        let allChatRows = state == nil ? sorted(chatList) : []
        let chats = allChatRows.isEmpty ? nil : SidebarChats(
            rows: visibleRows(allChatRows, limit: disclosure.limit(for: SidebarChats.disclosureKey, isFiltering: isFiltering),
                              selection: selection),
            allRows: allChatRows)

        let visibleByURL = Dictionary(
            visibleGroups.map { ($0.workspaceURL.standardizedFileURL, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var sections: [SidebarSection] = []
        for group in allGroups {
            let key = group.workspaceURL.standardizedFileURL
            let shownGroup = visibleByURL[key]
            let sessionRows = (shownGroup?.sessions ?? [])
                .filter { !grouped.contains($0.id) }
                .map { SidebarRow(content: .session($0)) }
            pinned += sessionRows.filter(\.isPinned)
            let list = nested(sessionRows.filter { !$0.isPinned } + (splitRowsByGroup[key] ?? []))
            if state != nil {
                listedRows += list.map { $0.listed(from: .project(key)) }
                continue
            }
            let allRows = sorted(list)
            guard isFiltering ? !allRows.isEmpty : (shownGroup != nil || !allRows.isEmpty) else { continue }
            let disclosureKey = disclosureKey(for: group)
            let isCollapsed = !isFiltering && disclosure.collapsedKeys.contains(disclosureKey)
            let rows = isCollapsed ? [] : visibleRows(
                allRows, limit: disclosure.limit(for: disclosureKey, isFiltering: isFiltering), selection: selection)
            sections.append(SidebarSection(
                group: shownGroup ?? group, rows: rows, allRows: allRows,
                isCollapsed: isCollapsed, disclosureKey: disclosureKey
            ))
        }
        let states = state.map {
            stateSections(listedRows, state: $0, isFiltering: isFiltering, disclosure: disclosure, selection: selection)
        } ?? []
        return Layout(pinned: sorted(nested(pinned)), chats: chats, sections: sections, states: states)
    }

    private static func stateSections(
        _ rows: [SidebarRow], state: (SessionRecord) -> TaskAttentionState, isFiltering: Bool,
        disclosure: SidebarDisclosure, selection: WindowItem?
    ) -> [SidebarStateSection] {
        let order = SidebarStateSection.order
        var rowsByState: [TaskAttentionState: [SidebarRow]] = [:]
        for row in rows {
            var urgent = order.count - 1
            func note(_ session: SessionRecord) { urgent = min(urgent, order.firstIndex(of: state(session)) ?? urgent) }
            row.sessions.forEach(note)
            row.children.forEach { $0.sessions.forEach(note) }
            row.hiddenChildren.forEach(note)
            rowsByState[order[urgent], default: []].append(row)
        }
        return order.compactMap { state in
            guard let listed = rowsByState[state] else { return nil }
            let allRows = sorted(listed)
            let key = SidebarStateSection.disclosureKey(for: state)
            let isCollapsed = !isFiltering && disclosure.collapsedKeys.contains(key)
            let shown = isCollapsed ? [] : visibleRows(
                allRows, limit: disclosure.limit(for: key, isFiltering: isFiltering), selection: selection)
            return SidebarStateSection(state: state, rows: shown, allRows: allRows, isCollapsed: isCollapsed)
        }
    }

    static func familyKey(for sessionID: UUID) -> String { "family:\(sessionID.uuidString)" }

    static let deepestNesting = 2

    static func nest(_ rows: [SidebarRow], collapsedKeys: Set<String> = [],
                     keepingShown: Set<UUID> = [], archivedParents: [UUID: UUID] = [:]) -> [SidebarRow] {
        var sessionsByID: [UUID: SessionRecord] = [:]
        for row in rows {
            if case let .session(session) = row.content { sessionsByID[session.id] = session }
        }
        var listedParents: [UUID: UUID] = [:]
        for id in sessionsByID.keys {
            var seen: Set<UUID> = [id]
            var parent = sessionsByID[id]?.parentTaskID
            while let candidate = parent, seen.insert(candidate).inserted {
                if sessionsByID[candidate] != nil { listedParents[id] = candidate; break }
                parent = archivedParents[candidate]
            }
        }
        guard !listedParents.isEmpty else { return rows }
        func top(of id: UUID) -> UUID {
            var current = id
            var seen: Set<UUID> = [id]
            while let parent = listedParents[current], seen.insert(parent).inserted { current = parent }
            return current
        }
        func isTopLevel(_ id: UUID) -> Bool {
            let family = top(of: id)
            return family == id || top(of: family) != family
        }
        var childrenByParent: [UUID: [SessionRecord]] = [:]
        for (id, session) in sessionsByID where !isTopLevel(id) {
            if let parent = listedParents[id] { childrenByParent[parent, default: []].append(session) }
        }
        func newestFirst(_ lhs: SessionRecord, _ rhs: SessionRecord) -> Bool {
            if lhs.updatedAt == rhs.updatedAt { return lhs.id.uuidString < rhs.id.uuidString }
            return lhs.updatedAt > rhs.updatedAt
        }
        func descendants(of id: UUID, seen: inout Set<UUID>) -> [SessionRecord] {
            var result: [SessionRecord] = []
            for child in (childrenByParent[id] ?? []).sorted(by: newestFirst) where seen.insert(child.id).inserted {
                result.append(child)
                result += descendants(of: child.id, seen: &seen)
            }
            return result
        }
        return rows.compactMap { row -> SidebarRow? in
            guard case let .session(session) = row.content else { return row }
            guard isTopLevel(session.id) else { return nil }
            var seen: Set<UUID> = [session.id]
            let family = descendants(of: session.id, seen: &seen)
            guard !family.isEmpty else { return row }
            var parent = row
            let collapsed = collapsedKeys.contains(familyKey(for: session.id))
            let shown = family.filter { !collapsed || keepingShown.contains($0.id) }
            parent.hiddenChildren = collapsed ? family.filter { !keepingShown.contains($0.id) } : []
            parent.children = zip(shown, places(of: shown, under: session.id, parents: listedParents,
                                                endsInSummary: !parent.hiddenChildren.isEmpty))
                .map { SidebarRow(content: .session($0), familyPlace: $1) }
            return parent
        }
    }

    private static func places(of shown: [SessionRecord], under top: UUID, parents: [UUID: UUID],
                               endsInSummary: Bool) -> [SidebarFamilyPlace] {
        var depthByID: [UUID: Int] = [top: 0]
        let depths = shown.map { task -> Int in
            var ancestor = parents[task.id]
            while let id = ancestor, depthByID[id] == nil { ancestor = parents[id] }
            let depth = min((ancestor.flatMap { depthByID[$0] } ?? 0) + 1, deepestNesting)
            depthByID[task.id] = depth
            return depth
        }
        var open: Set<Int> = endsInSummary ? [1] : []
        var places = zip(shown, depths).map { SidebarFamilyPlace(depth: $1, parentID: parents[$0.id]) }
        for index in depths.indices.reversed() {
            let depth = depths[index]
            places[index].continuingLevels = open.filter { $0 <= depth }
            open = open.filter { $0 < depth }.union([depth])
        }
        return places
    }

    static func disclosureKey(for group: WorkspaceGroup) -> String {
        if let project = group.project { return "project:\(project.id.uuidString)" }
        return "folder:\(ProjectSidebarPresentation.folderKey(for: group.workspaceURL))"
    }

    static func visibleRows(_ rows: [SidebarRow], limit: Int?, selection: WindowItem?) -> [SidebarRow] {
        guard let limit, rows.count > limit else { return rows }
        var shown = Array(rows.prefix(max(limit, 0)))
        if let selection, let selected = rows.dropFirst(shown.count).first(where: { $0.familyShows(selection) }) {
            shown.append(selected)
        }
        return rows.count - shown.count == 1 ? rows : shown
    }

    static func section(holding item: WindowItem, in layout: Layout) -> SidebarSection? {
        guard !layout.pinned.contains(where: { $0.familyShows(item) }) else { return nil }
        return layout.sections.first { section in section.allRows.contains { $0.familyShows(item) } }
    }

    static func disclosureKey(holding item: WindowItem, in layout: Layout) -> String? {
        if let section = section(holding: item, in: layout) { return section.disclosureKey }
        guard !layout.pinned.contains(where: { $0.familyShows(item) }) else { return nil }
        return layout.states.first { section in section.allRows.contains { $0.familyShows(item) } }?.disclosureKey
    }

    static func rowTitle(for session: SessionRecord, under group: WorkspaceGroup) -> String {
        rowTitle(for: session, projectNames: projectNames(for: group))
    }

    private static func rowTitle(for session: SessionRecord, projectNames: [String]) -> String {
        SessionTitleProjection.titleUnderProject(session, projectNames: projectNames + [session.workspaceURL.lastPathComponent])
    }

    static func chatRowTitle(for row: SidebarRow) -> String {
        switch row.content {
        case let .session(session):
            SessionTitleProjection.titleUnderProject(session, projectNames: [session.workspaceURL.lastPathComponent])
        case .split:
            row.title
        }
    }

    static func rowTitle(for row: SidebarRow, under group: WorkspaceGroup) -> String {
        rowTitle(for: row, projectNames: projectNames(for: group))
    }

    static func rowTitle(for row: SidebarRow, projectNames: [String]) -> String {
        switch row.content {
        case let .session(session):
            rowTitle(for: session, projectNames: projectNames)
        case let .split(split, members):
            split.customName ?? members.map {
                SessionTitleProjection.titleUnderProject($0, projectNames: projectNames)
            }.joined(separator: " + ")
        }
    }

    static func taskTitle(of session: SessionRecord, in groups: [WorkspaceGroup]) -> String {
        if let group = groups.first(where: { $0.sessions.contains { $0.id == session.id } }) {
            return rowTitle(for: session, under: group)
        }
        return chatRowTitle(for: SidebarRow(content: .session(session)))
    }

    static func listedPlace(of row: SidebarRow, in groups: [WorkspaceGroup]) -> SidebarListedPlace? {
        listedPlace(of: row) { key in
            groups.first { $0.workspaceURL.standardizedFileURL == key }.map { ($0, projectNames(for: $0)) }
        }
    }

    static func listedPlaces(in groups: [WorkspaceGroup]) -> (SidebarRow) -> SidebarListedPlace? {
        let projects = Dictionary(groups.map { ($0.workspaceURL.standardizedFileURL, ($0, projectNames(for: $0))) },
                                  uniquingKeysWith: { first, _ in first })
        return { listedPlace(of: $0) { projects[$0] } }
    }

    private static func listedPlace(of row: SidebarRow,
                                    project: (URL) -> (WorkspaceGroup, [String])?) -> SidebarListedPlace? {
        switch row.project {
        case nil:
            return nil
        case .chats:
            return SidebarListedPlace(title: chatRowTitle(for: row), subtitle: L10n.string("Chats"), projectName: nil)
        case let .project(key):
            guard let (group, names) = project(key) else { return nil }
            return SidebarListedPlace(title: rowTitle(for: row, projectNames: names), subtitle: group.displayName,
                                      projectName: group.project?.name)
        }
    }

    static func projectNames(for group: WorkspaceGroup) -> [String] {
        [group.displayName] + group.roots.map(\.lastPathComponent)
    }

    static func targetRow(in layout: Layout, selected: WindowItem, offset: Int) -> WindowItem? {
        let ids = layout.rows.map(\.id)
        guard !ids.isEmpty, offset != 0 else { return nil }
        let start = ids.firstIndex(of: selected) ?? (offset > 0 ? -1 : ids.count)
        let count = ids.count
        return ids[((start + offset) % count + count) % count]
    }

    static func adjacentRow(in layout: Layout, selected: WindowItem, offset: Int) -> WindowItem? {
        let ids = layout.rows.map(\.id)
        guard !ids.isEmpty, offset != 0 else { return nil }
        guard let index = ids.firstIndex(of: selected) else { return offset > 0 ? ids.first : ids.last }
        let target = index + offset
        return ids.indices.contains(target) ? ids[target] : nil
    }

    static func row(for item: WindowItem, in layout: Layout) -> WindowItem? {
        let rows = layout.rows
        if rows.contains(where: { $0.id == item }) { return item }
        guard case let .session(id) = item else { return nil }
        return rows.first { $0.sessions.contains { $0.id == id } }?.id
    }

    private static func sorted(_ rows: [SidebarRow]) -> [SidebarRow] {
        rows.map { (row: $0, date: $0.sortDate) }.sorted { lhs, rhs in
            if lhs.date == rhs.date { return lhs.row.id.sortKey < rhs.row.id.sortKey }
            return lhs.date > rhs.date
        }.map(\.row)
    }
}

extension WindowItem {
    var sortKey: String {
        switch self {
        case .home: "home"
        case let .session(id): "session-\(id.uuidString)"
        case let .split(id): "split-\(id.uuidString)"
        case let .personalAgent(agent): "agent-\(agent.accountID)-\(agent.agentID)-\(agent.roomID)"
        case let .remoteTask(remote): "remote-\(remote.hostID)-\(remote.taskID.uuidString)"
        case let .bot(id): "bot-\(id)"
        case let .mail(thread): "mail-\(thread.map { "\($0.accountID.uuidString)-\($0.threadID)" } ?? "")"
        case .calendar: "calendar"
        case let .notes(name): "notes-\(name ?? "")"
        }
    }
}

@MainActor @Observable
final class SidebarOrderHold {
    private(set) var revision = 0
    @ObservationIgnored private var listedAt: [UUID: Date] = [:]
    @ObservationIgnored private var listedStates: [UUID: TaskAttentionState] = [:]
    @ObservationIgnored private var listedIDs: Set<UUID>?
    @ObservationIgnored private var lastListing: (sessions: [SessionRecord], listed: [SessionRecord])?
    @ObservationIgnored private var listedProjects: [String] = []
    @ObservationIgnored private var holdsProjects = false

    init() {}

    func hold(_ held: [SessionRecord], listing sessions: [SessionRecord],
              state: ((SessionRecord) -> TaskAttentionState)? = nil) {
        hold(held, listing: sessions, state: state, listedIDs: nil)
    }

    func holdAll(showing shown: Set<UUID>, listing sessions: [SessionRecord],
                 state: ((SessionRecord) -> TaskAttentionState)? = nil) {
        guard let listed = listedIDs else {
            hold(sessions, listing: sessions, state: state, listedIDs: Set(sessions.lazy.map(\.id)).union(shown))
            return
        }
        let ids = listed.union(shown)
        hold(sessions.filter { ids.contains($0.id) }, listing: sessions, state: state, listedIDs: ids)
    }

    private func hold(_ held: [SessionRecord], listing sessions: [SessionRecord],
                      state: ((SessionRecord) -> TaskAttentionState)?, listedIDs: Set<UUID>?) {
        let listedAt = Dictionary(held.map { ($0.id, self.listedAt[$0.id] ?? $0.updatedAt) },
                                  uniquingKeysWith: { first, _ in first })
        let states = state.map { state in
            Dictionary(held.map { ($0.id, listedStates[$0.id] ?? state($0)) }, uniquingKeysWith: { first, _ in first })
        } ?? [:]
        guard listedAt != self.listedAt || states != listedStates || listedIDs != self.listedIDs else { return }
        let relists = Self.reorders(Self.listing(sessions, at: self.listedAt), Self.listing(sessions, at: listedAt))
            || Self.restates(sessions, from: listedStates, to: states, state: state)
            || (listedIDs != self.listedIDs && sessions.contains { session in
                (self.listedIDs?.contains(session.id) ?? true) != (listedIDs?.contains(session.id) ?? true)
            })
            || (holdsProjects && listedIDs == nil)
        self.listedAt = listedAt
        listedStates = states
        self.listedIDs = listedIDs
        if listedIDs == nil { holdsProjects = false }
        lastListing = nil
        if relists { revision += 1 }
    }

    private static func restates(_ sessions: [SessionRecord], from old: [UUID: TaskAttentionState],
                                 to new: [UUID: TaskAttentionState],
                                 state: ((SessionRecord) -> TaskAttentionState)?) -> Bool {
        guard old != new else { return false }
        return sessions.contains { session in
            let before = old[session.id], after = new[session.id]
            guard before != after else { return false }
            let live = state?(session)
            return (before ?? live) != (after ?? live)
        }
    }

    private static func reorders(_ before: [SessionRecord], _ after: [SessionRecord]) -> Bool {
        let moved = zip(before, after).compactMap { old, new -> (id: UUID, times: ClosedRange<Date>)? in
            old.updatedAt == new.updatedAt ? nil
                : (new.id, min(old.updatedAt, new.updatedAt)...max(old.updatedAt, new.updatedAt))
        }
        guard !moved.isEmpty else { return false }
        return zip(before, after).contains { old, new in
            moved.contains { $0.id != new.id && ($0.times.contains(old.updatedAt) || $0.times.contains(new.updatedAt)) }
        }
    }

    var heldStates: [UUID: TaskAttentionState] {
        _ = revision
        return listedStates
    }

    func listing(_ sessions: [SessionRecord]) -> [SessionRecord] {
        _ = revision
        if let last = lastListing, last.sessions == sessions { return last.listed }
        let listed: [SessionRecord]
        if let listedIDs, sessions.contains(where: { !listedIDs.contains($0.id) }) {
            listed = Self.listing(sessions.filter { listedIDs.contains($0.id) }, at: listedAt)
        } else {
            listed = Self.listing(sessions, at: listedAt)
        }
        lastListing = (sessions, listed)
        return listed
    }

    func listing(_ mirror: RemoteSidebarMirror) -> RemoteSidebarMirror {
        var listed = mirror
        listed.groups = mirror.groups.map {
            WorkspaceGroup(workspaceURL: $0.workspaceURL, sessions: listing($0.sessions), project: $0.project)
        }
        listed.chats = listing(mirror.chats)
        func key(_ group: WorkspaceGroup) -> String {
            mirror.projectIDs[group.workspaceURL.standardizedFileURL] ?? group.workspaceURL.path
        }
        let live = mirror.groups.map(key)
        if listedIDs != nil {
            let places = Dictionary(zip(listedProjects, listedProjects.indices), uniquingKeysWith: { first, _ in first })
            listed.groups = zip(live, listed.groups).enumerated().sorted { lhs, rhs in
                (places[lhs.element.0] ?? places.count, lhs.offset) < (places[rhs.element.0] ?? places.count, rhs.offset)
            }.map(\.element.1)
        }
        listedProjects = listed.groups.map(key)
        holdsProjects = listedProjects != live
        return listed
    }

    private static func listing(_ sessions: [SessionRecord], at listedAt: [UUID: Date]) -> [SessionRecord] {
        guard !listedAt.isEmpty, sessions.contains(where: { session in
            listedAt[session.id].map { session.updatedAt > $0 } ?? false
        }) else { return sessions }
        return sessions.map { session in
            guard let held = listedAt[session.id], session.updatedAt > held else { return session }
            var listed = session
            listed.updatedAt = held
            return listed
        }
    }
}
