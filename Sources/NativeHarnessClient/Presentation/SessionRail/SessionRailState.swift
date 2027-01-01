import Foundation
import Observation

enum SessionRailCardKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case environment
    case goal
    case settings
    case context
    case usage
    case connectors
    case progress
    case outputs
    case changes
    case servers
    case suggestions
    case agents
    case backgroundTasks
    case preview

    var id: String { rawValue }

    static let defaultOrder: [SessionRailCardKind] = allCases

    static let foldedByDefault: Set<SessionRailCardKind> = [.connectors, .context, .usage, .progress, .backgroundTasks]

    var canHide: Bool { self != .environment }

    var title: String {
        switch self {
        case .environment: L10n.string("Environment")
        case .goal: L10n.string("Goal")
        case .settings: L10n.string("Settings")
        case .context: L10n.string("Context")
        case .usage: L10n.string("Usage")
        case .connectors: L10n.string("Connectors")
        case .progress: L10n.string("Progress")
        case .outputs: L10n.string("Outputs")
        case .changes: L10n.string("Changes")
        case .servers: L10n.string("Servers")
        case .suggestions: L10n.string("Suggested tasks")
        case .agents: L10n.string("Agents")
        case .backgroundTasks: L10n.string("Background tasks")
        case .preview: L10n.string("Preview")
        }
    }

    fileprivate static func known(_ values: [String]) -> [SessionRailCardKind] {
        values.compactMap(SessionRailCardKind.init(rawValue:))
    }
}

struct SessionRailPreferences: Equatable, Sendable {
    private(set) var hidden: Set<SessionRailCardKind> = []
    private(set) var order: [SessionRailCardKind] = SessionRailCardKind.defaultOrder

    init(hidden: Set<SessionRailCardKind> = [], order: [SessionRailCardKind] = SessionRailCardKind.defaultOrder) {
        self.hidden = hidden.filter(\.canHide)
        self.order = order
    }

    var isDefault: Bool { hidden.isEmpty && resolvedOrder == SessionRailCardKind.defaultOrder }

    static func == (left: Self, right: Self) -> Bool {
        left.hidden == right.hidden && left.resolvedOrder == right.resolvedOrder
    }

    var resolvedOrder: [SessionRailCardKind] {
        var result: [SessionRailCardKind] = []
        for kind in order where !result.contains(kind) { result.append(kind) }
        let defaults = SessionRailCardKind.defaultOrder
        for (index, kind) in defaults.enumerated() where !result.contains(kind) {
            let earlier = defaults[..<index].reversed().first { result.contains($0) }
            let position = earlier.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(kind, at: position)
        }
        return result
    }

    func isHidden(_ kind: SessionRailCardKind) -> Bool { kind.canHide && hidden.contains(kind) }

    mutating func setHidden(_ kind: SessionRailCardKind, _ isHidden: Bool) {
        guard kind.canHide else { return }
        if isHidden { hidden.insert(kind) } else { hidden.remove(kind) }
    }

    mutating func move(_ kind: SessionRailCardKind, before target: SessionRailCardKind?) {
        guard kind != target else { return }
        var result = resolvedOrder.filter { $0 != kind }
        let position = target.flatMap { result.firstIndex(of: $0) } ?? result.count
        result.insert(kind, at: position)
        order = result
    }

    mutating func move(_ kind: SessionRailCardKind, by offset: Int, among shown: [SessionRailCardKind]) {
        guard offset != 0, let index = shown.firstIndex(of: kind) else { return }
        let destination = index + offset
        guard shown.indices.contains(destination) else { return }
        let neighbor = shown[destination]
        var result = resolvedOrder.filter { $0 != kind }
        guard let neighborIndex = result.firstIndex(of: neighbor) else { return }
        result.insert(kind, at: offset < 0 ? neighborIndex : neighborIndex + 1)
        order = result
    }

    mutating func reset() {
        hidden = []
        order = SessionRailCardKind.defaultOrder
    }
}

extension SessionRailPreferences: Codable {
    private enum CodingKeys: String, CodingKey { case hidden, order }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let hidden = SessionRailCardKind.known(try container.decodeIfPresent([String].self, forKey: .hidden) ?? [])
        let order = SessionRailCardKind.known(try container.decodeIfPresent([String].self, forKey: .order) ?? [])
        self.init(hidden: Set(hidden), order: order.isEmpty ? SessionRailCardKind.defaultOrder : order)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
        try container.encode(resolvedOrder.map(\.rawValue), forKey: .order)
    }
}

struct SessionRailFolds: Equatable, Sendable {
    private(set) var opened: Set<SessionRailCardKind> = []
    private(set) var folded: Set<SessionRailCardKind> = []

    init(opened: Set<SessionRailCardKind> = [], folded: Set<SessionRailCardKind> = []) {
        self.opened = opened.intersection(SessionRailCardKind.foldedByDefault)
        self.folded = folded.subtracting(SessionRailCardKind.foldedByDefault)
    }

    var isDefault: Bool { opened.isEmpty && folded.isEmpty }

    func isFolded(_ kind: SessionRailCardKind) -> Bool {
        SessionRailCardKind.foldedByDefault.contains(kind) ? !opened.contains(kind) : folded.contains(kind)
    }

    mutating func setFolded(_ kind: SessionRailCardKind, _ isFolded: Bool) {
        if SessionRailCardKind.foldedByDefault.contains(kind) {
            if isFolded { opened.remove(kind) } else { opened.insert(kind) }
        } else {
            if isFolded { folded.insert(kind) } else { folded.remove(kind) }
        }
    }

    mutating func setAll(folded isFolded: Bool, kinds: [SessionRailCardKind] = SessionRailCardKind.allCases) {
        for kind in kinds { setFolded(kind, isFolded) }
    }
}

extension SessionRailFolds: Codable {
    private enum CodingKeys: String, CodingKey { case opened, folded }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            opened: Set(SessionRailCardKind.known(try container.decodeIfPresent([String].self, forKey: .opened) ?? [])),
            folded: Set(SessionRailCardKind.known(try container.decodeIfPresent([String].self, forKey: .folded) ?? [])))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(opened.map(\.rawValue).sorted(), forKey: .opened)
        try container.encode(folded.map(\.rawValue).sorted(), forKey: .folded)
    }
}

@MainActor
@Observable
final class SessionRailPreferenceStore {
    static let defaultsKey = "Yardlet.sessionRail"

    private(set) var preferences: SessionRailPreferences
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .yardlet) {
        self.defaults = defaults
        preferences = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(SessionRailPreferences.self, from: $0) } ?? SessionRailPreferences()
    }

    func update(_ change: (inout SessionRailPreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        preferences = next
        if next.isDefault {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

struct SessionRailVisibility: Equatable, Sendable {
    var defaultShown = true
    private(set) var raisedTaskID: UUID?
    private(set) var fittingTaskIDs: Set<UUID> = []

    init(defaultShown: Bool = true) {
        self.defaultShown = defaultShown
    }

    func isInline(_ taskID: UUID, shown: Bool) -> Bool { shown && fittingTaskIDs.contains(taskID) }

    func isRaised(_ taskID: UUID, shown: Bool) -> Bool { raisedTaskID == taskID && !isInline(taskID, shown: shown) }

    func isOnScreen(_ taskID: UUID, shown: Bool) -> Bool { isInline(taskID, shown: shown) || isRaised(taskID, shown: shown) }

    mutating func toggle(for taskID: UUID?, shown: inout Bool) {
        guard let taskID else {
            shown.toggle()
            defaultShown = shown
            raisedTaskID = nil
            return
        }
        if isRaised(taskID, shown: shown) {
            raisedTaskID = nil
        } else if isInline(taskID, shown: shown) {
            shown = false
        } else {
            shown = true
            raisedTaskID = fittingTaskIDs.contains(taskID) ? nil : taskID
        }
        defaultShown = shown
    }

    mutating func setFits(_ fits: Bool, for taskID: UUID, shown: Bool) {
        if fits {
            fittingTaskIDs.insert(taskID)
            if shown, raisedTaskID == taskID { raisedTaskID = nil }
        } else {
            fittingTaskIDs.remove(taskID)
        }
    }

    mutating func dismissRaised() { raisedTaskID = nil }

    mutating func forget(_ taskID: UUID) {
        if raisedTaskID == taskID { raisedTaskID = nil }
    }
}

@MainActor
@Observable
final class SessionRailWindowState {
    var visibility: SessionRailVisibility
    @ObservationIgnored private weak var workspaces: TaskWorkspaceStore?
    private var shownWithoutWorkspace: [UUID: Bool] = [:]
    @ObservationIgnored private var restoredSwitch: Bool?
    private var hasWindowSwitch: Bool { restoredSwitch != nil }
    @ObservationIgnored private var tasksAwaitingSwitch: Set<UUID> = []
    @ObservationIgnored private var openTasksAwaitingSwitch: [UUID] = []
    @ObservationIgnored private var hasKeptOpenTasksSwitch = false

    init(defaultShown: Bool? = true, workspaces: TaskWorkspaceStore? = nil) {
        visibility = SessionRailVisibility(defaultShown: defaultShown ?? true)
        restoredSwitch = defaultShown
        self.workspaces = workspaces
    }

    private func workspace(_ taskID: UUID) -> TaskWorkspaceState? { workspaces?.loadedState(for: taskID) }

    func isShown(_ taskID: UUID) -> Bool {
        if let workspace = workspace(taskID) { return workspace.showsSessionRail ?? visibility.defaultShown }
        return shownWithoutWorkspace[taskID] ?? visibility.defaultShown
    }

    func isInline(_ taskID: UUID) -> Bool { visibility.isInline(taskID, shown: isShown(taskID)) }

    func isRaised(_ taskID: UUID) -> Bool { visibility.isRaised(taskID, shown: isShown(taskID)) }

    func isOnScreen(_ taskID: UUID) -> Bool { visibility.isOnScreen(taskID, shown: isShown(taskID)) }

    func restoreWindowSwitch(_ shown: Bool) {
        guard restoredSwitch == nil else { return }
        if visibility.defaultShown != shown { visibility.defaultShown = shown }
        restoredSwitch = shown
        for id in tasksAwaitingSwitch.union(openTasksAwaitingSwitch) { keepSwitch(shown, for: id) }
        tasksAwaitingSwitch = []
        openTasksAwaitingSwitch = []
    }

    func keepOpenTasksSwitch(_ openTaskIDs: () -> [UUID]) {
        guard !hasKeptOpenTasksSwitch else { return }
        hasKeptOpenTasksSwitch = true
        let ids = openTaskIDs()
        if let restoredSwitch {
            for id in ids { keepSwitch(restoredSwitch, for: id) }
        } else {
            openTasksAwaitingSwitch = ids
        }
    }

    private func keepSwitch(_ shown: Bool, for taskID: UUID) {
        guard taskID != TaskWorkspaceStore.draftID else { return }
        if let workspace = workspace(taskID) {
            if workspace.showsSessionRail == nil { workspace.showsSessionRail = shown }
        } else if shownWithoutWorkspace[taskID] == nil {
            shownWithoutWorkspace[taskID] = shown
        }
    }

    func toggle(for taskID: UUID?) {
        var shown = taskID.map(isShown) ?? visibility.defaultShown
        visibility.toggle(for: taskID, shown: &shown)
        guard let taskID else { return }
        if let workspace = workspace(taskID) {
            workspace.showsSessionRail = shown
        } else {
            shownWithoutWorkspace[taskID] = shown
        }
    }

    func setFits(_ fits: Bool, for taskID: UUID) {
        if hasWindowSwitch { keepSwitch(visibility.defaultShown, for: taskID) } else { tasksAwaitingSwitch.insert(taskID) }
        guard visibility.fittingTaskIDs.contains(taskID) != fits else { return }
        visibility.setFits(fits, for: taskID, shown: isShown(taskID))
    }

    func dismissRaised() {
        guard visibility.raisedTaskID != nil else { return }
        visibility.dismissRaised()
    }

    func forget(_ taskID: UUID) {
        guard visibility.raisedTaskID == taskID else { return }
        visibility.forget(taskID)
    }

    func toggleTitle(for taskID: UUID?) -> String {
        let onScreen = taskID.map(isOnScreen) ?? visibility.defaultShown
        return L10n.string(onScreen ? "Hide session rail" : "Show session rail")
    }
}

enum SessionRailPlacement {
    static var width: CGFloat { NewDesign.shows(.windowRoom) ? DesignMetrics.info : 280 }
    static let cardSpacing: CGFloat = 10
    static var minimumAloneWidth: CGFloat {
        NewDesign.shows(.windowRoom) ? width + NarrowWindowLayout.conversationMinimum : 611
    }
    static var minimumBesidePanelWidth: CGFloat { width + TaskWorkspaceSizes.minimumConversationWidth }

    static func fits(sessionWidth: CGFloat, panelOpen: Bool) -> Bool {
        sessionWidth >= (panelOpen ? minimumBesidePanelWidth : minimumAloneWidth)
    }
}
