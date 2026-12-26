import Foundation

enum WindowDragSubject: Equatable {
    case windowTab(WindowItem)
    case pane(sessionID: UUID)
    case panelTab(owner: UUID, tab: String)
    case listedTask(UUID)

    var task: UUID? {
        switch self {
        case let .windowTab(.session(id)): id
        case .windowTab: nil
        case let .pane(id), let .listedTask(id): id
        case let .panelTab(_, tab): TaskSurfaceNavigationProjection.taskID(inTab: tab)
        }
    }

    var isTab: Bool {
        switch self {
        case .windowTab, .panelTab: true
        case .pane, .listedTask: false
        }
    }
}

enum WindowDropTarget: Equatable {
    case windowTabs(index: Int)
    case pane(UUID?, SplitDirection)
    case swapPane(UUID)
    case panelTabs(owner: UUID, index: Int)
}

struct WindowDragPreview: Equatable {
    var title: String
    var systemName: String? = nil
    var harness: HarnessKind? = nil
}

struct WindowDropGeometry {
    struct Strip {
        var frame: CGRect
        var tabs: [CGRect]
        var ids: [AnyHashable] = []

        func id(before index: Int) -> AnyHashable? { ids.indices.contains(index) ? ids[index] : nil }
    }

    struct Pane {
        var paneID: UUID?
        var sessionID: UUID?
        var frame: CGRect
    }

    var windowTabs: Strip?
    var panes: [Pane] = []
    var panelStrips: [UUID: Strip] = [:]

    func target(for subject: WindowDragSubject, at point: CGPoint) -> WindowDropTarget? {
        if let strip = windowTabs, strip.frame.contains(point) {
            switch subject {
            case .windowTab, .pane, .listedTask:
                return .windowTabs(index: Self.index(at: point.x, in: strip))
            case .panelTab:
                return subject.task.map { _ in .windowTabs(index: Self.index(at: point.x, in: strip)) }
            }
        }
        if case let .panelTab(owner, _) = subject {
            if let strip = panelStrips[owner], strip.frame.contains(point) {
                return .panelTabs(owner: owner, index: Self.index(at: point.x, in: strip))
            }
            if panelStrips.values.contains(where: { $0.frame.contains(point) }) { return nil }
        }
        guard let task = subject.task,
              let pane = panes.first(where: { $0.frame.contains(point) }),
              pane.sessionID != task else { return nil }
        let local = CGPoint(x: point.x - pane.frame.minX, y: point.y - pane.frame.minY)
        if case .pane = subject, let paneID = pane.paneID, Self.isMiddle(local, of: pane.frame.size) {
            return .swapPane(paneID)
        }
        return .pane(pane.paneID, PaneDropEdge.edge(for: local, in: pane.frame.size))
    }

    static func isMiddle(_ point: CGPoint, of size: CGSize) -> Bool {
        let x = point.x / max(size.width, 1), y = point.y / max(size.height, 1)
        return (0.25...0.75).contains(x) && (1.0 / 3...2.0 / 3).contains(y)
    }

    static func index(at x: CGFloat, in strip: Strip) -> Int {
        strip.tabs.firstIndex { x < $0.midX } ?? strip.tabs.count
    }
}

enum PaneDropEdge {
    static func edge(for location: CGPoint, in size: CGSize) -> SplitDirection {
        guard size.width > 0, size.height > 0 else { return .right }
        let x = location.x / size.width
        let y = location.y / size.height
        let distances: [(SplitDirection, CGFloat)] = [(.left, x), (.right, 1 - x), (.up, y), (.down, 1 - y)]
        return distances.min { $0.1 < $1.1 }?.0 ?? .right
    }
}
