import Foundation

struct TaskCommandTargets: Equatable, Sendable {
    enum PinTarget: Equatable, Sendable {
        case session(UUID, isPinned: Bool)
        case split(UUID, isPinned: Bool)

        var isPinned: Bool {
            switch self {
            case let .session(_, isPinned), let .split(_, isPinned): isPinned
            }
        }
    }

    var previousRow: WindowItem?
    var nextRow: WindowItem?
    var sessionNeedingAttention: UUID?
    var pin: PinTarget?
    var markUnread: UUID?
    var archive: UUID?

    static func make(
        layout: SidebarProjection.Layout,
        selection: WindowItem,
        shownSession: SessionRecord?,
        sidebarSessions: [SessionRecord],
        splits: [SplitGroup],
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = []
    ) -> TaskCommandTargets {
        let shown = selection == .home ? nil : shownSession
        let selectedRow = SidebarProjection.row(for: selection, in: layout)
            ?? shown.flatMap { SidebarProjection.row(for: .session($0.id), in: layout) }
            ?? selection
        var pin: PinTarget?
        if case let .split(id) = selection, let split = splits.first(where: { $0.id == id }) {
            pin = .split(id, isPinned: split.isPinned)
        } else if let shown {
            pin = .session(shown.id, isPinned: shown.isPinned)
        }
        return TaskCommandTargets(
            previousRow: SidebarProjection.adjacentRow(in: layout, selected: selectedRow, offset: -1),
            nextRow: SidebarProjection.adjacentRow(in: layout, selected: selectedRow, offset: 1),
            sessionNeedingAttention: TaskAttentionProjection.nextSession(
                in: sidebarSessions,
                excluding: shown?.id,
                details: details,
                shellBusy: shellBusy
            ),
            pin: pin,
            markUnread: shown.flatMap { $0.hasUnreadUpdate ? nil : $0.id },
            archive: shown?.id
        )
    }
}
