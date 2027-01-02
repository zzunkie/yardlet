import Foundation
import Observation
import YardletRemote

extension AppModel {
    func alertsOnThisComputer() async -> Bool {
        guard let remoteControl else { return true }
        return await remoteControl.server.hostAlerts()
    }

    func reviewRemotePresence() {
        guard let server = remoteControl?.server else { return }
        Task { await server.reviewPresence() }
    }

    func watchShownTasksForPresence() {
        withObservationTracking {
            _ = store.selectedSessionID
            for window in splitWindows.stores {
                _ = window.focusedSessionID
                _ = splitWindows.isSeen(window.id)
                _ = splitWindows.isShowingHome(window.id)
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.reviewRemotePresence()
                self.watchShownTasksForPresence()
            }
        }
    }

    func withdrawTurnEndNotifications(for sessionID: UUID) {
        let statuses: [SessionStatus] = [.completed, .failed]
        systemNotificationCenter.removeNotifications(
            identifiers: statuses.map { "yardlet-session-\(sessionID.uuidString)-\($0.rawValue)" })
    }

    func noteAgentScreenInput(_ payload: HarnessEventPayload, in ownerID: UUID) {
        let ledger = DeskPresence.shared.agentInput
        let prefix = "\(ownerID.uuidString)/"
        switch payload {
        case let .activityStarted(activity) where ComputerUseInput.acts(kind: activity.kind, title: activity.title):
            ledger.began("\(prefix)\(activity.id)")
        case let .activityCompleted(activity):
            ledger.ended("\(prefix)\(activity.id)")
        case .turnCompleted, .turnStopped, .turnCutOff:
            ledger.endAll(prefix: prefix)
        case let .sessionStatusChanged(status) where status == .failed || status == .completed || status == .ready:
            ledger.endAll(prefix: prefix)
        case let .error(_, recoverable, _) where !recoverable:
            ledger.endAll(prefix: prefix)
        default:
            break
        }
    }

    func endAgentScreenInput(for ownerID: UUID) {
        DeskPresence.shared.agentInput.endAll(prefix: "\(ownerID.uuidString)/")
    }
}

extension AppModelRemoteBridge {
    func shownTaskIDs(among taskIDs: Set<String>) -> Set<String> {
        guard let model, model.applicationAttention?.isActive != false else { return [] }
        return taskIDs.filter { taskID in session(taskID).map { model.isSessionVisible($0.id) } ?? false }
    }

    func taskSeenElsewhere(_ taskID: String) {
        guard let model, let session = session(taskID) else { return }
        model.withdrawApprovalNotifications(for: session.id)
    }
}
