import Foundation
import YardletRemote

enum RemoteAttentionNotice {
    static func identifier(hostID: String, taskID: String) -> String {
        "yardlet.remote.\(hostID).\(taskID)"
    }

    static func withdrawn(hostID: String, event: RemoteEvent) -> String? {
        guard let taskID = event.taskId,
              event.previousState == .waiting || event.previousState == .unread,
              event.state != .waiting || event.announces == false,
              notification(hostID: hostID, hostName: "", event: event) == nil else { return nil }
        return identifier(hostID: hostID, taskID: taskID)
    }

    static func notification(hostID: String, hostName: String, event: RemoteEvent,
                             offersAllowOnce: Bool = false) -> SystemNotification? {
        guard let taskID = event.taskId, let state = event.state else { return nil }
        let body: String
        switch state {
        case .waiting where event.announces != false:
            body = event.summary ?? (event.pendingRequest == .input ? L10n.string("Waiting for your answer")
                                                                    : L10n.string("Waiting for your approval"))
        case .unread where (event.previousState == .active || event.previousState == .waiting) && event.announces != false:
            body = event.indicator == .failed ? L10n.string("Failed") : L10n.string("Finished")
        default:
            return nil
        }
        let title = [hostName, event.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let allowsOnce = offersAllowOnce && state == .waiting && event.requestId != nil
        return SystemNotification(title: title, body: body, identifier: identifier(hostID: hostID, taskID: taskID),
                                  target: SystemNotificationTarget(remoteTask: RemoteTaskReveal(hostID: hostID, taskID: taskID),
                                                                   requestID: allowsOnce ? event.requestId : nil),
                                  offersAllowOnce: allowsOnce, showsWhileActive: state == .waiting)
    }
}
