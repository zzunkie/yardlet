import Foundation
import UWP
import WinUI

@MainActor
struct SidebarDrops {
    struct Header {
        let project: Project
        let view: FrameworkElement
    }

    var viewport: FrameworkElement
    var rows: [SidebarTaskRow] = []
    var combining: [SidebarTaskRow] = []
    var projects: [Header] = []
    var projectsTitle: FrameworkElement?
    var layout: SidebarProjection.Layout

    func spot(for task: SessionRecord, at point: CGPoint, in root: UIElement,
              moves: () -> TaskProjectMove.Options, makesProjects: Bool) -> TaskDrag.Spot? {
        guard let shown = TaskDrag.frame(of: viewport, in: root), shown.contains(point) else { return nil }
        return place(for: task, at: point, in: root, moves: moves, makesProjects: makesProjects).map { Self.cut($0, to: shown) }
    }

    static func cut(_ spot: TaskDrag.Spot, to shown: CGRect) -> TaskDrag.Spot {
        var part = spot.frame
        if spot.shape == .line {
            part.origin.y = max(shown.minY, min(part.minY, shown.maxY - part.height))
        } else {
            part = part.intersection(shown)
        }
        return part.isEmpty ? spot : .init(place: spot.place, frame: part, shape: spot.shape)
    }

    private func place(for task: SessionRecord, at point: CGPoint, in root: UIElement,
                       moves: () -> TaskProjectMove.Options, makesProjects: Bool) -> TaskDrag.Spot? {
        func frame(_ element: FrameworkElement) -> CGRect? {
            TaskDrag.frame(of: element, in: root).flatMap { $0.contains(point) ? $0 : nil }
        }
        for row in rows {
            guard let frame = frame(row.entry.view) else { continue }
            return row.isSplit ? split(row, holding: task.id, frame: frame) : nest(task.id, on: row, at: point, frame: frame)
        }
        for row in combining {
            guard let frame = frame(row.entry.view) else { continue }
            if row.isSplit { return split(row, holding: task.id, frame: frame) }
            return row.id == task.id ? nil : .init(place: .combine(row.id), frame: frame, shape: .row)
        }
        for header in projects {
            guard let frame = frame(header.view) else { continue }
            guard moves().allows(header.project) else { return nil }
            return .init(place: .project(header.project), frame: frame, shape: .row)
        }
        if let title = projectsTitle.flatMap(frame), makesProjects, moves().canMakeProject {
            let inset = SidebarStyle.labelLeading - SidebarStyle.rowInset
            return .init(place: .newProject, frame: title.insetBy(dx: -inset, dy: 0), shape: .row)
        }
        return nil
    }

    private func split(_ row: SidebarTaskRow, holding task: UUID, frame: CGRect) -> TaskDrag.Spot? {
        row.memberIDs.contains(task) ? nil : .init(place: .split(row.id), frame: frame, shape: .row)
    }

    private func nest(_ task: UUID, on row: SidebarTaskRow, at point: CGPoint, frame: CGRect) -> TaskDrag.Spot? {
        let drop = TaskNesting.drop(at: point.y - frame.minY, height: frame.height)
        guard let parent = TaskNesting.parent(of: task, dropped: drop, on: row.id, in: layout) else { return nil }
        let place = TaskDrag.Place.nest(under: parent, row: row.id, drop)
        guard drop != .under else { return .init(place: place, frame: frame, shape: .area(radius: SidebarStyle.rowCornerRadius)) }
        let lead = Double(row.depth) * SidebarStyle.familyIndent + SidebarStyle.gutterWidth / 4
        let y = drop == .above ? frame.minY - 1.75 : frame.maxY - 0.75
        return .init(place: place, frame: CGRect(x: frame.minX + lead, y: y, width: max(0, frame.width - lead - 4), height: 2.5),
                     shape: .line)
    }
}

@MainActor
final class SidebarDragScroll {
    private let scroller: ScrollViewer
    private var offset: Double?
    private static let drift: Double = 60
    nonisolated private static let zone: Double = 30
    nonisolated private static let slowest: Double = 80
    nonisolated private static let fastest: Double = 700

    init(in scroller: ScrollViewer) {
        self.scroller = scroller
    }

    func move(at point: CGPoint, in root: UIElement, seconds: Double) -> Bool {
        guard let frame = TaskDrag.frame(of: scroller, in: root), frame.contains(point) else { return stop() }
        let speed = Self.speed(at: point.y - frame.minY, in: frame.height)
        guard speed != 0 else { return stop() }
        let shown = scroller.verticalOffset
        let from = offset.flatMap { abs($0 - shown) < Self.drift ? $0 : nil } ?? shown
        let next = min(max(0, from + speed * seconds), scroller.scrollableHeight)
        guard next != from else { return stop() }
        offset = next
        _ = try? scroller.changeView(nil, next, nil, true)
        return true
    }

    private func stop() -> Bool {
        offset = nil
        return false
    }

    nonisolated static func speed(at y: Double, in height: Double) -> Double {
        let zone = min(zone, height / 4)
        guard zone > 0, y >= 0, y <= height else { return 0 }
        let depth = max(zone - y, y - (height - zone))
        guard depth > 0 else { return 0 }
        let speed = slowest + (fastest - slowest) * depth / zone
        return y < height / 2 ? -speed : speed
    }
}

extension TaskSidebar {
    func takeDrags(_ drag: TaskDrag) {
        drag.targets.sidebar = { [weak self, weak drag] task, point in
            guard let self, let drag, let session = self.session(task) else { return nil }
            return self.drops.spot(for: session, at: point, in: drag.root, moves: { self.projectMoves(of: session) },
                                   makesProjects: self.managesProjects)
        }
        drag.targets.carried = { [weak self] task in self?.carry(task) }
        drag.targets.scroll = { [weak self, weak drag] point, seconds in
            guard let self, let drag else { return false }
            return self.scroll(withDragAt: point, in: drag.root, seconds: seconds)
        }
    }
}
