import Foundation

enum TerminalLocation: String, CaseIterable, Sendable {
    case bottom
    case right

    static let key = "YardletTerminalLocation"

    static func current(in defaults: UserDefaults = .yardlet) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .bottom
    }
}

enum TaskSurfaceNavigationProjection {
    struct PanelState: Codable, Equatable {
        var trailingSurfaceID: String?
        var isTerminalPresented: Bool
        var trailingTabs: [String]
        var recentTrailingTabs: [String]

        init(trailingSurfaceID: String? = nil, isTerminalPresented: Bool = false,
             trailingTabs: [String] = [], recentTrailingTabs: [String] = []) {
            self.trailingSurfaceID = trailingSurfaceID
            self.isTerminalPresented = isTerminalPresented
            self.trailingTabs = trailingTabs
            self.recentTrailingTabs = recentTrailingTabs
        }

        private enum CodingKeys: String, CodingKey {
            case trailingSurfaceID, isTerminalPresented, trailingTabs, recentTrailingTabs
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            trailingSurfaceID = try container.decodeIfPresent(String.self, forKey: .trailingSurfaceID)
            isTerminalPresented = try container.decodeIfPresent(Bool.self, forKey: .isTerminalPresented) ?? false
            trailingTabs = try container.decodeIfPresent([String].self, forKey: .trailingTabs) ?? []
            recentTrailingTabs = try container.decodeIfPresent([String].self, forKey: .recentTrailingTabs) ?? []
        }

        var showsTerminal: Bool {
            isTerminalPresented || trailingSurfaceID == TaskSurfaceNavigationProjection.terminalID
        }
    }

    enum Placement: Equatable {
        case primary
        case trailing
        case bottom
    }

    static let trailingTabIDs = ["diff", "files", "sideChat"]
    static let simulatorChoiceID = "simulator"
    static let browserChoiceID = "browser"
    static let launcherID = "launcher"
    static let defaultTrailingTabID = launcherID
    static let sidePanelToggleID = "workspace"
    static let terminalID = "terminal"
    static let maxTabsPerKind = 9
    private static let fileTabPrefix = "file:"

    static func fileTabID(_ path: String) -> String { fileTabPrefix + path }

    static func filePath(inTab id: String?) -> String? {
        guard let id, id.hasPrefix(fileTabPrefix), id.count > fileTabPrefix.count else { return nil }
        return String(id.dropFirst(fileTabPrefix.count))
    }

    private static let taskTabPrefix = "task:"
    private static let browserTabPrefix = "browser:"
    private static let simulatorTabPrefix = "simulator:"

    static func browserTabID(_ key: UUID) -> String { browserTabPrefix + key.uuidString }

    static func browserKey(inTab id: String?) -> UUID? {
        guard let id, id.hasPrefix(browserTabPrefix) else { return nil }
        return UUID(uuidString: String(id.dropFirst(browserTabPrefix.count)))
    }

    static func browserKeys(in state: PanelState) -> [UUID] {
        state.trailingTabs.compactMap { browserKey(inTab: $0) }
    }

    static func latestBrowserTab(in state: PanelState) -> String? {
        state.recentTrailingTabs.first { browserKey(inTab: $0) != nil && state.trailingTabs.contains($0) }
            ?? state.trailingTabs.last { browserKey(inTab: $0) != nil }
    }

    static func simulatorTabID(_ key: UUID) -> String { simulatorTabPrefix + key.uuidString }

    static func simulatorKey(inTab id: String?) -> UUID? {
        guard let id, id.hasPrefix(simulatorTabPrefix) else { return nil }
        return UUID(uuidString: String(id.dropFirst(simulatorTabPrefix.count)))
    }

    static func simulatorKeys(in state: PanelState) -> [UUID] {
        let recent = state.recentTrailingTabs.filter(state.trailingTabs.contains).compactMap { simulatorKey(inTab: $0) }
        let rest = state.trailingTabs.compactMap { simulatorKey(inTab: $0) }.filter { !recent.contains($0) }
        return recent + rest
    }

    static func taskTabID(_ id: UUID) -> String { taskTabPrefix + id.uuidString }

    static func taskID(inTab id: String) -> UUID? {
        id.hasPrefix(taskTabPrefix) ? UUID(uuidString: String(id.dropFirst(taskTabPrefix.count))) : nil
    }

    static func isTab(_ id: String) -> Bool {
        trailingTabIDs.contains(id) || id == terminalID || taskID(inTab: id) != nil || browserKey(inTab: id) != nil
            || simulatorKey(inTab: id) != nil || filePath(inTab: id) != nil
    }

    static func focusedIndex(surfaceIDs: [String], focusedID: String?) -> Int? {
        guard !surfaceIDs.isEmpty else { return nil }
        if let focusedID, let index = surfaceIDs.firstIndex(of: focusedID) {
            return index
        }
        return 0
    }

    static func targetSurfaceID(
        in surfaceIDs: [String],
        focusedID: String?,
        offset: Int
    ) -> String? {
        guard let index = focusedIndex(surfaceIDs: surfaceIDs, focusedID: focusedID) else { return nil }
        let targetIndex = index + offset
        guard surfaceIDs.indices.contains(targetIndex) else { return nil }
        return surfaceIDs[targetIndex]
    }

    static func placement(for surfaceID: String) -> Placement {
        switch surfaceID {
        case "terminal": .bottom
        case "diff", browserChoiceID, "sideChat", "files", simulatorChoiceID, "subtask", TaskPanelDetail.surfaceID,
             launcherID:
            .trailing
        default:
            isTab(surfaceID) ? .trailing : .primary
        }
    }

    static func initialPanelState(surfaceID: String?, newBrowserKey: UUID = UUID()) -> PanelState {
        switch surfaceID {
        case "diff", "sideChat", "files", sidePanelToggleID, launcherID:
            reconciled(PanelState(trailingSurfaceID: surfaceID))
        case browserChoiceID:
            reconciled(PanelState(trailingSurfaceID: browserTabID(newBrowserKey)))
        case "terminal":
            PanelState(isTerminalPresented: true)
        case "full":
            reconciled(PanelState(trailingSurfaceID: browserTabID(newBrowserKey), isTerminalPresented: true))
        default:
            PanelState()
        }
    }

    static func reopenedTrailingTab(in state: PanelState) -> String {
        state.recentTrailingTabs.first(where: state.trailingTabs.contains)
            ?? state.trailingTabs.last
            ?? defaultTrailingTabID
    }

    static func showing(_ surfaceID: String, in state: PanelState) -> PanelState {
        var next = state
        next.trailingSurfaceID = surfaceID
        return reconciled(next)
    }

    static func addingTrailingTab(_ surfaceID: String, in state: PanelState) -> PanelState {
        guard !state.trailingTabs.contains(surfaceID) else { return state }
        var next = state
        next.trailingTabs.append(surfaceID)
        next.recentTrailingTabs.append(surfaceID)
        return reconciled(next)
    }

    static func hidingTrailing(_ state: PanelState) -> PanelState {
        var next = state
        next.trailingSurfaceID = nil
        return reconciled(next)
    }

    static func closingTrailingTab(_ surfaceID: String, in state: PanelState) -> PanelState {
        closingTrailingTabs([surfaceID], in: state)
    }

    static func closingTrailingTabs(_ surfaceIDs: [String], in state: PanelState) -> PanelState {
        let closing = Set(surfaceIDs)
        var next = state
        next.trailingTabs.removeAll { closing.contains($0) }
        next.recentTrailingTabs.removeAll { closing.contains($0) }
        if let shown = next.trailingSurfaceID, closing.contains(shown) {
            if filePath(inTab: shown) != nil, let index = state.trailingTabs.firstIndex(of: shown) {
                next.trailingSurfaceID = state.trailingTabs.dropFirst(index + 1).first { !closing.contains($0) }
                    ?? next.trailingTabs.last
            } else {
                next.trailingSurfaceID = next.recentTrailingTabs.first(where: next.trailingTabs.contains)
                    ?? next.trailingTabs.last
            }
        }
        return reconciled(next)
    }

    static func movingTab(_ surfaceID: String, before: String?, in state: PanelState) -> PanelState {
        guard surfaceID != before, let from = state.trailingTabs.firstIndex(of: surfaceID) else { return state }
        var next = state
        next.trailingTabs.remove(at: from)
        let index = before.flatMap { next.trailingTabs.firstIndex(of: $0) } ?? next.trailingTabs.endIndex
        next.trailingTabs.insert(surfaceID, at: index)
        return reconciled(next)
    }

    static func otherTabs(than surfaceID: String, in state: PanelState) -> [String] {
        state.trailingTabs.filter { $0 != surfaceID }
    }

    static func tabs(rightOf surfaceID: String, in state: PanelState) -> [String] {
        guard let index = state.trailingTabs.firstIndex(of: surfaceID) else { return [] }
        return Array(state.trailingTabs[(index + 1)...])
    }

    static func addingBrowserTab(_ key: UUID, after: UUID?, in state: PanelState) -> PanelState {
        let id = browserTabID(key)
        guard !state.trailingTabs.contains(id) else { return state }
        var next = state
        let anchor = after.map(browserTabID).flatMap { next.trailingTabs.firstIndex(of: $0) }
            ?? next.trailingTabs.lastIndex { browserKey(inTab: $0) != nil }
        if let anchor { next.trailingTabs.insert(id, at: anchor + 1) } else { next.trailingTabs.append(id) }
        next.recentTrailingTabs.append(id)
        return reconciled(next)
    }

    static func showingNewBrowserTab(_ key: UUID, after: String?, in state: PanelState) -> PanelState {
        let id = browserTabID(key)
        var next = state
        if let after, let index = next.trailingTabs.firstIndex(of: after) {
            next.trailingTabs.insert(id, at: index + 1)
        }
        return showing(id, in: next)
    }

    static func frontingBrowserTab(_ key: UUID, in state: PanelState) -> PanelState {
        let id = browserTabID(key)
        guard state.trailingTabs.contains(id), state.trailingSurfaceID != id else { return state }
        if browserKey(inTab: state.trailingSurfaceID) != nil { return showing(id, in: state) }
        var next = state
        next.recentTrailingTabs.removeAll { $0 == id }
        let firstBrowser = next.recentTrailingTabs.firstIndex { browserKey(inTab: $0) != nil }
        let afterShown = next.trailingSurfaceID == nil ? 0 : min(1, next.recentTrailingTabs.count)
        next.recentTrailingTabs.insert(id, at: max(afterShown, firstBrowser ?? next.recentTrailingTabs.count))
        return reconciled(next)
    }

    static func expandingLegacyBrowserTab(in state: PanelState, keys: [UUID], fronted: Int) -> PanelState {
        let legacy = browserChoiceID
        guard state.trailingTabs.contains(legacy) || state.trailingSurfaceID == legacy else { return state }
        let ids = keys.map(browserTabID)
        let frontedID = ids.indices.contains(fronted) ? ids[fronted] : ids.first
        var next = state
        if let index = next.trailingTabs.firstIndex(of: legacy) {
            next.trailingTabs.replaceSubrange(index...index, with: ids)
        } else {
            next.trailingTabs.append(contentsOf: ids)
        }
        let others = ids.filter { $0 != frontedID }
        if let index = next.recentTrailingTabs.firstIndex(of: legacy) {
            next.recentTrailingTabs.replaceSubrange(index...index, with: frontedID.map { [$0] } ?? [])
        } else if let frontedID {
            next.recentTrailingTabs.append(frontedID)
        }
        next.recentTrailingTabs.append(contentsOf: others)
        if next.trailingSurfaceID == legacy { next.trailingSurfaceID = frontedID }
        return reconciled(next)
    }

    static func replacingLegacySimulatorTab(in state: PanelState, key: UUID) -> PanelState {
        let legacy = simulatorChoiceID
        let id = simulatorTabID(key)
        var next = state
        next.trailingTabs = next.trailingTabs.map { $0 == legacy ? id : $0 }
        next.recentTrailingTabs = next.recentTrailingTabs.map { $0 == legacy ? id : $0 }
        if next.trailingSurfaceID == legacy { next.trailingSurfaceID = id }
        return next
    }

    static func showingTerminal(in state: PanelState, at location: TerminalLocation) -> PanelState {
        switch location {
        case .bottom:
            var next = state
            next.isTerminalPresented = true
            return next
        case .right:
            var next = showing(terminalID, in: state)
            next.isTerminalPresented = false
            return next
        }
    }

    static func hidingTerminal(_ state: PanelState) -> PanelState {
        var next = state
        next.isTerminalPresented = false
        return next.trailingTabs.contains(terminalID) ? closingTrailingTab(terminalID, in: next) : next
    }

    static func relocatingTerminal(_ state: PanelState, to location: TerminalLocation) -> PanelState {
        switch location {
        case .bottom:
            guard state.trailingTabs.contains(terminalID) else { return state }
            let wasShown = state.trailingSurfaceID == terminalID
            var next = closingTrailingTab(terminalID, in: state)
            if wasShown { next.isTerminalPresented = true }
            return next
        case .right:
            return state.isTerminalPresented ? showingTerminal(in: state, at: .right) : state
        }
    }

    static func closingAllPanels(_ state: PanelState) -> PanelState {
        var next = hidingTrailing(state)
        next.isTerminalPresented = false
        return next
    }

    static func reconciled(_ state: PanelState) -> PanelState {
        var next = state
        var seen = Set<String>()
        next.trailingTabs = next.trailingTabs.filter { isTab($0) && seen.insert($0).inserted }
        seen.removeAll()
        next.recentTrailingTabs = next.recentTrailingTabs.filter {
            next.trailingTabs.contains($0) && seen.insert($0).inserted
        }
        if next.trailingSurfaceID == sidePanelToggleID {
            next.trailingSurfaceID = reopenedTrailingTab(in: next)
        }
        if let shown = next.trailingSurfaceID, isTab(shown) {
            if !next.trailingTabs.contains(shown) { next.trailingTabs.append(shown) }
            next.recentTrailingTabs.removeAll { $0 == shown }
            next.recentTrailingTabs.insert(shown, at: 0)
        }
        return next
    }

    static func toggledPanelState(current: PanelState, targetID: String, newBrowserKey: UUID = UUID(),
                                  terminalLocation: TerminalLocation = .bottom) -> PanelState {
        switch targetID {
        case "chat":
            return closingAllPanels(current)
        case terminalID:
            return current.showsTerminal ? hidingTerminal(current) : showingTerminal(in: current, at: terminalLocation)
        case sidePanelToggleID:
            return current.trailingSurfaceID == nil
                ? showing(reopenedTrailingTab(in: current), in: current)
                : hidingTrailing(current)
        case browserChoiceID:
            if browserKey(inTab: current.trailingSurfaceID) != nil { return hidingTrailing(current) }
            return showing(latestBrowserTab(in: current) ?? browserTabID(newBrowserKey), in: current)
        case "diff", "sideChat", "files":
            return current.trailingSurfaceID == targetID
                ? hidingTrailing(current)
                : showing(targetID, in: current)
        default:
            return current
        }
    }
}
