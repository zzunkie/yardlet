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

extension TaskSidebar {
    func takeDrags(_ drag: TaskDrag) {
        drag.targets.sidebar = { [weak self, weak drag] task, point in
            guard let self, let drag, let session = self.session(task) else { return nil }
            return self.drops.spot(for: session, at: point, in: drag.root, moves: { self.projectMoves(of: session) },
                                   makesProjects: self.managesProjects)
        }
    }
}
