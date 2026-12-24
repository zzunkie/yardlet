import Foundation

extension RemoteHostModel {
    var connectionProblem: (failure: PrivateFeedbackContext.Failure, message: String?)? {
        switch connection {
        case .unreachable: (.init(kind: "remoteConnection", code: "unreachable"), connectionFailure)
        case .removed: (.init(kind: "remoteConnection", code: "removed"), nil)
        case .connecting, .connected, .stopped: nil
        }
    }
}
