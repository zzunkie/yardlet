import Foundation

struct SimulatorDeviceMenu: Equatable {
    enum Item: Equatable {
        case useInThisTask(heldBy: String)
        case disconnect
        case revokeAgentAccess
        case shutDown
        case startedByYardletNote
    }

    var devices: [SimulatorListEntry]
    var items: [Item]

    @MainActor
    static func make(for task: UUID, tab: UUID, in center: SimulatorCenter, taskTitle: (UUID) -> String?,
                     approvals: SimulatorApprovals? = nil) -> Self {
        let entries = center.entries(for: task, tab: tab)
        guard let attached = entries.first(where: \.isAttachedHere) else { return Self(devices: entries, items: []) }
        var items: [Item] = []
        if let holder = attached.claimingTask, holder != task, attached.device.identity.kind.isPhysical {
            items.append(.useInThisTask(heldBy: taskTitle(holder) ?? L10n.string("Another task")))
        }
        items.append(.disconnect)
        if approvals?.isApprovedAnywhere(center.original(of: attached.device.identity)) == true {
            items.append(.revokeAgentAccess)
        }
        if attached.isStartedByYardlet, !center.attachesCopy(attached.device.identity, for: task) {
            if attached.device.state.isRunning { items.append(.shutDown) }
            items.append(.startedByYardletNote)
        }
        return Self(devices: entries, items: items)
    }
}
