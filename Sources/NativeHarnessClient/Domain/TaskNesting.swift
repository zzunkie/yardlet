import Foundation

enum TaskNesting {
    enum Drop: Hashable, Sendable {
        case under
        case above, below
    }

    struct Parent: Identifiable, Hashable, Sendable {
        let id: UUID
        let title: String
    }

    struct Options: Equatable, Sendable {
        var levelUp: UUID?
        var isNested = false
        var parents: [Parent] = []

        static let none = Options()
    }

    static func drop(at y: Double, height: Double) -> Drop {
        if y < height / 4 { return .above }
        if y > height * 3 / 4 { return .below }
        return .under
    }

    static func parent(of task: UUID, dropped drop: Drop, on target: UUID,
                       in layout: SidebarProjection.Layout) -> UUID?? {
        guard task != target, let list = list(showing: target, in: layout), list.shows(task) else { return nil }
        if drop == .under, !list.takesTasks(target) { return nil }
        let parent = drop == .under ? target : list.drawnParents[target]
        guard parent != list.drawnParents[task], parent.map({ !list.isDrawn($0, under: task) }) ?? true
        else { return nil }
        return .some(parent)
    }

    static func options(for task: UUID, in layout: SidebarProjection.Layout) -> Options {
        guard let list = list(showing: task, in: layout) else { return .none }
        let current = list.drawnParents[task]
        return Options(
            levelUp: current.flatMap { list.drawnParents[$0] },
            isNested: current != nil,
            parents: list.rows.compactMap { row in
                guard case let .session(session) = row.content, session.id != current, list.takesTasks(session.id),
                      !list.isDrawn(session.id, under: task) else { return nil }
                return Parent(id: session.id, title: list.title(row))
            })
    }

    static func flattening(moving task: UUID, under parent: UUID?,
                           in layout: SidebarProjection.Layout) -> [UUID: UUID]? {
        guard let list = list(showing: task, in: layout) else { return [:] }
        var parents = list.listedParents
        parents[task] = parent.flatMap { list.shows($0) ? $0 : nil }
        func chain(of id: UUID) -> [UUID]? {
            var chain = [id]
            while let next = parents[chain[chain.count - 1]] {
                guard !chain.contains(next) else { return nil }
                chain.append(next)
            }
            return chain
        }
        guard let moved = chain(of: task) else { return nil }
        guard moved.count - 1 <= SidebarProjection.deepestNesting else { return nil }
        var flat: [UUID: UUID] = [:]
        for case let .session(session) in list.rows.map(\.content) where session.id != task {
            guard let chain = chain(of: session.id), chain.contains(task),
                  chain.count - 1 > SidebarProjection.deepestNesting else { continue }
            flat[session.id] = chain[chain.count - SidebarProjection.deepestNesting]
        }
        return flat
    }

    private struct List {
        let rows: [SidebarRow]
        let title: (SidebarRow) -> String
        let listedParents: [UUID: UUID]
        let drawnParents: [UUID: UUID]
        let depths: [UUID: Int]

        init(_ rows: [SidebarRow], title: @escaping (SidebarRow) -> String) {
            self.title = title
            var listed: [UUID: UUID] = [:], drawn: [UUID: UUID] = [:], depths: [UUID: Int] = [:]
            var shown: [SidebarRow] = []
            for row in rows {
                shown.append(row)
                guard case let .session(top) = row.content else { continue }
                var latest = [top.id]
                for child in row.children {
                    shown.append(child)
                    guard case let .session(task) = child.content, let place = child.familyPlace else { continue }
                    listed[task.id] = place.parentID
                    depths[task.id] = place.depth
                    guard place.depth >= 1, place.depth <= latest.count else { continue }
                    drawn[task.id] = latest[place.depth - 1]
                    latest = Array(latest.prefix(place.depth)) + [task.id]
                }
            }
            self.rows = shown.filter { if case .session = $0.content { true } else { false } }
            listedParents = listed
            drawnParents = drawn
            self.depths = depths
        }

        func shows(_ task: UUID) -> Bool { rows.contains { $0.id == .session(task) } }

        func takesTasks(_ task: UUID) -> Bool { (depths[task] ?? 0) < SidebarProjection.deepestNesting }

        func isDrawn(_ task: UUID, under ancestor: UUID) -> Bool {
            var current: UUID? = task
            var seen: Set<UUID> = []
            while let id = current, seen.insert(id).inserted {
                if id == ancestor { return true }
                current = drawnParents[id]
            }
            return false
        }
    }

    private static func list(showing task: UUID, in layout: SidebarProjection.Layout) -> List? {
        let lists = [List(layout.pinned, title: \.title)]
            + (layout.chats.map { [List($0.rows, title: SidebarProjection.chatRowTitle)] } ?? [])
            + layout.sections.map { section in
                List(section.rows) { SidebarProjection.rowTitle(for: $0, under: section.group) }
            }
        return lists.first { $0.shows(task) }
    }
}
