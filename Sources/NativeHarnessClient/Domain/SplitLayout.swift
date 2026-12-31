import Foundation

enum SplitAxis: String, Codable, Sendable {
    case horizontal
    case vertical
}

enum SplitDirection: String, Codable, Sendable, CaseIterable {
    case right
    case down
    case left
    case up

    var axis: SplitAxis { self == .right || self == .left ? .horizontal : .vertical }
    var placesAfter: Bool { self == .right || self == .down }
}

enum PaneFocusDirection: String, Codable, Sendable, CaseIterable {
    case left
    case right
    case up
    case down
}

struct RemoteTaskRef: Codable, Hashable, Sendable {
    var hostID: String
    var taskID: UUID
}

struct SplitPane: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var sessionID: UUID?
    var agent: PersonalAgentIdentity?
    var remote: RemoteTaskRef?

    init(id: UUID = UUID(), sessionID: UUID? = nil, agent: PersonalAgentIdentity? = nil, remote: RemoteTaskRef? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.agent = sessionID == nil ? agent : nil
        self.remote = sessionID == nil && agent == nil ? remote : nil
    }

    var isEmpty: Bool { sessionID == nil && agent == nil && remote == nil }
}

indirect enum SplitNode: Codable, Hashable, Sendable {
    case pane(SplitPane)
    case branch(axis: SplitAxis, children: [SplitNode], fractions: [Double])

    private enum CodingKeys: String, CodingKey {
        case kind, id, sessionID, agent, remote, axis, children, fractions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if try container.decodeIfPresent(String.self, forKey: .kind) == "branch" {
            self = .branch(
                axis: try container.decodeIfPresent(SplitAxis.self, forKey: .axis) ?? .horizontal,
                children: try container.decodeIfPresent([SplitNode].self, forKey: .children) ?? [],
                fractions: try container.decodeIfPresent([Double].self, forKey: .fractions) ?? []
            )
        } else {
            self = .pane(SplitPane(
                id: try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                sessionID: try container.decodeIfPresent(UUID.self, forKey: .sessionID),
                agent: try? container.decodeIfPresent(PersonalAgentIdentity.self, forKey: .agent),
                remote: try? container.decodeIfPresent(RemoteTaskRef.self, forKey: .remote)
            ))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .pane(pane):
            try container.encode("pane", forKey: .kind)
            try container.encode(pane.id, forKey: .id)
            try container.encodeIfPresent(pane.sessionID, forKey: .sessionID)
            try container.encodeIfPresent(pane.agent, forKey: .agent)
            try container.encodeIfPresent(pane.remote, forKey: .remote)
        case let .branch(axis, children, fractions):
            try container.encode("branch", forKey: .kind)
            try container.encode(axis, forKey: .axis)
            try container.encode(children, forKey: .children)
            try container.encode(fractions, forKey: .fractions)
        }
    }

    var panes: [SplitPane] {
        switch self {
        case let .pane(pane): [pane]
        case let .branch(_, children, _): children.flatMap(\.panes)
        }
    }

    func frames(in bounds: SplitRect = .unit) -> [UUID: SplitRect] {
        switch self {
        case let .pane(pane):
            return [pane.id: bounds]
        case let .branch(axis, children, fractions):
            var result: [UUID: SplitRect] = [:]
            var offset = 0.0
            for (child, fraction) in zip(children, fractions) {
                let rect = axis == .horizontal
                    ? SplitRect(x: bounds.x + bounds.width * offset, y: bounds.y,
                                width: bounds.width * fraction, height: bounds.height)
                    : SplitRect(x: bounds.x, y: bounds.y + bounds.height * offset,
                                width: bounds.width, height: bounds.height * fraction)
                result.merge(child.frames(in: rect)) { first, _ in first }
                offset += fraction
            }
            return result
        }
    }

    func splitting(_ target: UUID, direction: SplitDirection, with newPane: SplitPane) -> SplitNode {
        switch self {
        case let .pane(pane):
            guard pane.id == target else { return self }
            let children: [SplitNode] = direction.placesAfter
                ? [.pane(pane), .pane(newPane)]
                : [.pane(newPane), .pane(pane)]
            return .branch(axis: direction.axis, children: children, fractions: [0.5, 0.5])
        case let .branch(axis, children, fractions):
            if axis == direction.axis,
               let index = children.firstIndex(where: { if case let .pane(pane) = $0 { pane.id == target } else { false } }) {
                var children = children
                var fractions = fractions
                let half = fractions[index] / 2
                fractions[index] = half
                let insertion = direction.placesAfter ? index + 1 : index
                children.insert(.pane(newPane), at: insertion)
                fractions.insert(half, at: insertion)
                return .branch(axis: axis, children: children, fractions: fractions)
            }
            return .branch(
                axis: axis,
                children: children.map { $0.splitting(target, direction: direction, with: newPane) },
                fractions: fractions
            )
        }
    }

    func removing(_ target: UUID) -> SplitNode? {
        switch self {
        case let .pane(pane):
            return pane.id == target ? nil : self
        case let .branch(axis, children, fractions):
            var kept: [(SplitNode, Double)] = []
            for (child, fraction) in zip(children, fractions) {
                if let remaining = child.removing(target) { kept.append((remaining, fraction)) }
            }
            return SplitNode.branch(axis: axis, children: kept.map(\.0), fractions: kept.map(\.1))
                .normalized()
        }
    }

    func mapPanes(_ transform: (SplitPane) -> SplitPane) -> SplitNode {
        switch self {
        case let .pane(pane):
            return .pane(transform(pane))
        case let .branch(axis, children, fractions):
            return .branch(axis: axis, children: children.map { $0.mapPanes(transform) }, fractions: fractions)
        }
    }

    func resizing(at path: [Int], fractions newFractions: [Double]) -> SplitNode {
        guard case let .branch(axis, children, fractions) = self else { return self }
        guard let first = path.first else {
            guard newFractions.count == children.count else { return self }
            return SplitNode.branch(axis: axis, children: children, fractions: newFractions).normalized() ?? self
        }
        guard children.indices.contains(first) else { return self }
        var resized = children
        resized[first] = children[first].resizing(at: Array(path.dropFirst()), fractions: newFractions)
        return .branch(axis: axis, children: resized, fractions: fractions)
    }

    func normalized() -> SplitNode? {
        switch self {
        case .pane:
            return self
        case let .branch(axis, children, fractions):
            var shares = fractions.count == children.count ? fractions : Array(repeating: 1, count: children.count)
            shares = shares.map { $0.isFinite && $0 > 0 ? $0 : 1 }
            var flattened: [(SplitNode, Double)] = []
            for (child, share) in zip(children, shares) {
                guard let child = child.normalized() else { continue }
                if case let .branch(childAxis, grandchildren, childFractions) = child, childAxis == axis {
                    for (grandchild, childShare) in zip(grandchildren, childFractions) {
                        flattened.append((grandchild, share * childShare))
                    }
                } else {
                    flattened.append((child, share))
                }
            }
            guard !flattened.isEmpty else { return nil }
            guard flattened.count > 1 else { return flattened[0].0 }
            let total = flattened.map(\.1).reduce(0, +)
            return .branch(
                axis: axis,
                children: flattened.map(\.0),
                fractions: flattened.map { $0.1 / total }
            )
        }
    }
}

struct SplitRect: Equatable, Sendable {
    static let unit = SplitRect(x: 0, y: 0, width: 1, height: 1)

    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }
}

struct SplitGroup: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var customName: String?
    var isPinned: Bool
    private(set) var anchorSessionID: UUID?
    private(set) var root: SplitNode
    private(set) var focusedPaneID: UUID

    init(
        id: UUID = UUID(),
        customName: String? = nil,
        isPinned: Bool = false,
        anchorSessionID: UUID? = nil,
        root: SplitNode,
        focusedPaneID: UUID? = nil
    ) {
        self.id = id
        self.customName = customName
        self.isPinned = isPinned
        self.anchorSessionID = anchorSessionID
        self.root = root
        self.focusedPaneID = focusedPaneID ?? root.panes.first?.id ?? UUID()
        normalize()
    }

    private enum CodingKeys: String, CodingKey {
        case id, customName, isPinned, anchorSessionID, root, focusedPaneID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        customName = try container.decodeIfPresent(String.self, forKey: .customName)
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        anchorSessionID = try container.decodeIfPresent(UUID.self, forKey: .anchorSessionID)
        root = try container.decodeIfPresent(SplitNode.self, forKey: .root) ?? .pane(SplitPane())
        focusedPaneID = try container.decodeIfPresent(UUID.self, forKey: .focusedPaneID) ?? UUID()
        normalize()
    }

    var panes: [SplitPane] { root.panes }

    var isVertical: Bool {
        if case .branch(.vertical, _, _) = root { true } else { false }
    }

    var focusedPane: SplitPane {
        panes.first { $0.id == focusedPaneID } ?? panes[0]
    }

    var focusedSessionID: UUID? { focusedPane.sessionID }

    var sessionIDs: [UUID] { panes.compactMap(\.sessionID) }

    var agent: PersonalAgentIdentity? { panes.lazy.compactMap(\.agent).first }

    var remoteTasks: [RemoteTaskRef] { panes.compactMap(\.remote) }

    var isComplete: Bool { panes.count > 1 && (!sessionIDs.isEmpty || agent != nil || !remoteTasks.isEmpty) }

    var remainingItem: WindowItem {
        if let agent = focusedPane.agent { return .personalAgent(agent) }
        if let remote = focusedPane.remote { return .remoteTask(remote) }
        return (focusedSessionID ?? sessionIDs.first).map(WindowItem.session) ?? agent.map(WindowItem.personalAgent)
            ?? remoteTasks.first.map(WindowItem.remoteTask) ?? .home
    }

    func pane(hosting sessionID: UUID) -> SplitPane? {
        panes.first { $0.sessionID == sessionID }
    }

    func pane(hostingAgent agent: PersonalAgentIdentity) -> SplitPane? {
        panes.first { $0.agent == agent }
    }

    func pane(hostingRemote remote: RemoteTaskRef) -> SplitPane? {
        panes.first { $0.remote == remote }
    }

    @discardableResult
    mutating func split(
        _ direction: SplitDirection,
        from paneID: UUID? = nil,
        placing sessionID: UUID? = nil,
        agent: PersonalAgentIdentity? = nil,
        remote: RemoteTaskRef? = nil
    ) -> UUID {
        if agent != nil, sessionID == nil, panes.count > 1, let held = panes.first(where: { $0.agent != nil }) {
            closePane(held.id)
        }
        let target = paneID.flatMap { id in panes.contains { $0.id == id } ? id : nil } ?? focusedPaneID
        let pane = SplitPane(sessionID: sessionID, agent: agent, remote: remote)
        root = root.splitting(target, direction: direction, with: pane)
        focusedPaneID = pane.id
        normalize()
        return pane.id
    }

    @discardableResult
    mutating func closePane(_ id: UUID) -> SplitPane? {
        guard let removed = panes.first(where: { $0.id == id }), panes.count > 1 else { return nil }
        let frames = root.frames()
        guard let remaining = root.removing(id) else { return nil }
        root = remaining
        if focusedPaneID == id, let removedFrame = frames[id] {
            focusedPaneID = nearestPane(to: removedFrame, among: frames)?.id ?? panes[0].id
        }
        normalize()
        return removed
    }

    @discardableResult
    mutating func focus(paneID: UUID) -> Bool {
        guard panes.contains(where: { $0.id == paneID }), focusedPaneID != paneID else { return false }
        focusedPaneID = paneID
        return true
    }

    @discardableResult
    mutating func moveFocus(_ direction: PaneFocusDirection) -> Bool {
        let frames = root.frames()
        guard let current = frames[focusedPaneID] else { return false }
        let epsilon = 1e-6
        let candidates = panes.compactMap { pane -> (SplitPane, SplitRect)? in
            guard pane.id != focusedPaneID, let rect = frames[pane.id] else { return nil }
            let inDirection = switch direction {
            case .left: rect.maxX <= current.x + epsilon
            case .right: rect.x >= current.maxX - epsilon
            case .up: rect.maxY <= current.y + epsilon
            case .down: rect.y >= current.maxY - epsilon
            }
            return inDirection ? (pane, rect) : nil
        }
        guard let target = candidates.min(by: {
            navigationKey($0.1, direction: direction, from: current)
                < navigationKey($1.1, direction: direction, from: current)
        }) else { return false }
        return focus(paneID: target.0.id)
    }

    mutating func resize(at path: [Int], fractions: [Double]) {
        root = root.resizing(at: path, fractions: fractions)
        normalize()
    }

    mutating func place(_ sessionID: UUID, in paneID: UUID) {
        root = root.mapPanes { pane in
            var pane = pane
            if pane.id == paneID {
                pane.sessionID = sessionID
                pane.agent = nil
                pane.remote = nil
            } else if pane.sessionID == sessionID { pane.sessionID = nil }
            return pane
        }
        focusedPaneID = paneID
        normalize()
    }

    mutating func swap(_ first: UUID, _ second: UUID) {
        guard let a = panes.first(where: { $0.id == first }), let b = panes.first(where: { $0.id == second }),
              first != second else { return }
        root = root.mapPanes { pane in
            var pane = pane
            if pane.id == first { (pane.sessionID, pane.agent, pane.remote) = (b.sessionID, b.agent, b.remote) }
            else if pane.id == second { (pane.sessionID, pane.agent, pane.remote) = (a.sessionID, a.agent, a.remote) }
            return pane
        }
        focusedPaneID = second
        normalize()
    }

    mutating func removeSession(_ sessionID: UUID) {
        guard let pane = pane(hosting: sessionID) else { return }
        if panes.count > 1 {
            closePane(pane.id)
        } else {
            root = .pane(SplitPane(id: pane.id))
            normalize()
        }
    }

    mutating func place(agent: PersonalAgentIdentity, in paneID: UUID) {
        root = root.mapPanes { pane in
            var pane = pane
            if pane.id == paneID { pane = SplitPane(id: pane.id, agent: agent) }
            else if pane.agent != nil { pane.agent = nil }
            return pane
        }
        focusedPaneID = paneID
        normalize()
    }

    mutating func removeAgent(_ agent: PersonalAgentIdentity) {
        guard let pane = pane(hostingAgent: agent) else { return }
        if panes.count > 1 {
            closePane(pane.id)
        } else {
            root = .pane(SplitPane(id: pane.id))
            normalize()
        }
    }

    mutating func place(remote: RemoteTaskRef, in paneID: UUID) {
        root = root.mapPanes { pane in
            if pane.id == paneID { return SplitPane(id: pane.id, remote: remote) }
            var pane = pane
            if pane.remote == remote { pane.remote = nil }
            return pane
        }
        focusedPaneID = paneID
        normalize()
    }

    mutating func removeRemote(where matches: (RemoteTaskRef) -> Bool) {
        for pane in panes where pane.remote.map(matches) == true {
            if panes.count > 1 {
                closePane(pane.id)
            } else {
                root = .pane(SplitPane(id: pane.id))
                normalize()
            }
        }
    }

    mutating func retainSessions(_ known: Set<UUID>) {
        for sessionID in sessionIDs where !known.contains(sessionID) {
            removeSession(sessionID)
        }
    }

    private func nearestPane(to rect: SplitRect, among frames: [UUID: SplitRect]) -> SplitPane? {
        panes.min { lhs, rhs in
            distance(frames[lhs.id], rect) < distance(frames[rhs.id], rect)
        }
    }

    private func distance(_ lhs: SplitRect?, _ rhs: SplitRect) -> Double {
        guard let lhs else { return .infinity }
        return abs(lhs.midX - rhs.midX) + abs(lhs.midY - rhs.midY)
    }

    private func navigationKey(
        _ rect: SplitRect,
        direction: PaneFocusDirection,
        from current: SplitRect
    ) -> (Double, Double) {
        switch direction {
        case .left: (current.x - rect.maxX, abs(rect.midY - current.midY))
        case .right: (rect.x - current.maxX, abs(rect.midY - current.midY))
        case .up: (current.y - rect.maxY, abs(rect.midX - current.midX))
        case .down: (rect.y - current.maxY, abs(rect.midX - current.midX))
        }
    }

    private mutating func normalize() {
        var root = self.root.normalized() ?? .pane(SplitPane())
        var usedPanes = Set<UUID>()
        var usedSessions = Set<UUID>()
        var usedRemotes = Set<RemoteTaskRef>()
        var hasAgent = false
        root = root.mapPanes { pane in
            var pane = pane
            if !usedPanes.insert(pane.id).inserted { pane.id = UUID() }
            if let sessionID = pane.sessionID, !usedSessions.insert(sessionID).inserted {
                pane.sessionID = nil
            }
            if pane.agent != nil {
                if pane.sessionID != nil || hasAgent { pane.agent = nil } else { hasAgent = true }
            }
            if let remote = pane.remote, pane.sessionID != nil || pane.agent != nil || !usedRemotes.insert(remote).inserted {
                pane.remote = nil
            }
            return pane
        }
        self.root = root
        if !root.panes.contains(where: { $0.id == focusedPaneID }) {
            focusedPaneID = root.panes[0].id
        }
        let sessions = root.panes.compactMap(\.sessionID)
        if anchorSessionID.map({ !sessions.contains($0) }) ?? true {
            anchorSessionID = sessions.first
        }
        if let name = customName?.trimmingCharacters(in: .whitespacesAndNewlines), name.isEmpty {
            customName = nil
        }
    }
}

enum WindowItem: Codable, Hashable, Sendable {
    case home
    case session(UUID)
    case split(UUID)
    case personalAgent(PersonalAgentIdentity)
    case remoteTask(RemoteTaskRef)
    case bot(String)
    case mail(MailThreadKey?)
    case calendar
    case notes(String?)

    private enum CodingKeys: String, CodingKey {
        case kind, id, agent, remote, bot, thread, note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try? container.decodeIfPresent(UUID.self, forKey: .id)
        switch try container.decodeIfPresent(String.self, forKey: .kind) {
        case "session": self = id.map(WindowItem.session) ?? .home
        case "split": self = id.map(WindowItem.split) ?? .home
        case "personalAgent":
            self = (try? container.decodeIfPresent(PersonalAgentIdentity.self, forKey: .agent)).map(WindowItem.personalAgent) ?? .home
        case "remoteTask":
            self = (try? container.decodeIfPresent(RemoteTaskRef.self, forKey: .remote)).map(WindowItem.remoteTask) ?? .home
        case "bot": self = (try? container.decodeIfPresent(String.self, forKey: .bot)).map(WindowItem.bot) ?? .home
        case "mail": self = .mail(try? container.decodeIfPresent(MailThreadKey.self, forKey: .thread))
        case "calendar": self = .calendar
        case "notes": self = .notes(try? container.decodeIfPresent(String.self, forKey: .note))
        default: self = .home
        }
    }

    var section: ShellSection {
        switch self {
        case .mail: .mail
        case .calendar: .calendar
        case .notes: .notes
        case .home, .session, .split, .personalAgent, .remoteTask, .bot: .tasks
        }
    }

    var isSingletonInWindow: Bool {
        switch self {
        case .home, .calendar: true
        case .session, .split, .personalAgent, .remoteTask, .bot, .mail, .notes: false
        }
    }

    var isTaskContent: Bool {
        switch self {
        case .session, .split, .personalAgent, .remoteTask: true
        case .home, .bot, .mail, .calendar, .notes: false
        }
    }

    var personalAgent: PersonalAgentIdentity? {
        if case let .personalAgent(agent) = self { agent } else { nil }
    }

    var remoteTask: RemoteTaskRef? {
        if case let .remoteTask(remote) = self { remote } else { nil }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .home:
            try container.encode("home", forKey: .kind)
        case let .session(id):
            try container.encode("session", forKey: .kind)
            try container.encode(id, forKey: .id)
        case let .split(id):
            try container.encode("split", forKey: .kind)
            try container.encode(id, forKey: .id)
        case let .personalAgent(agent):
            try container.encode("personalAgent", forKey: .kind)
            try container.encode(agent, forKey: .agent)
        case let .remoteTask(remote):
            try container.encode("remoteTask", forKey: .kind)
            try container.encode(remote, forKey: .remote)
        case let .bot(id):
            try container.encode("bot", forKey: .kind)
            try container.encode(id, forKey: .bot)
        case let .mail(thread):
            try container.encode("mail", forKey: .kind)
            try container.encodeIfPresent(thread, forKey: .thread)
        case .calendar:
            try container.encode("calendar", forKey: .kind)
        case let .notes(name):
            try container.encode("notes", forKey: .kind)
            try container.encodeIfPresent(name, forKey: .note)
        }
    }
}
