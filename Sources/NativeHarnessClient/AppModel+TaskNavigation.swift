import Foundation

extension AppModel {
    func revealTask(_ sessionID: UUID) {
        guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
        splits.activate(.session(sessionID))
        taskSurfaceRevealRequest += 1
        withdrawApprovalNotifications(for: sessionID)
        withdrawTurnEndNotifications(for: sessionID)
        reviewRemotePresence()
    }

    func revealNewTask() {
        splits.showNewTask()
        taskSurfaceRevealRequest += 1
    }
}
