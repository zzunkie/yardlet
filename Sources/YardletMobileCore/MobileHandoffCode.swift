import Foundation
import YardletRemote

public enum MobileHandoffCode {
    public enum Outcome: Equatable, Sendable {
        case taken
        case notTaken
        case gone
        case retry(RemoteError?)

        public var closesField: Bool {
            switch self {
            case .taken, .notTaken, .gone: true
            case .retry: false
            }
        }
    }

    public static func site(task: RemoteTask?, tab: RemoteBrowserTab?, spent: Set<String>) -> String? {
        guard let task, task.attention == .waiting, task.pendingKind == "browserHandoff",
              let requestID = tab?.requestId, !requestID.isEmpty, !spent.contains(requestID),
              let site = task.codeField?.site.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty
        else { return nil }
        return site
    }

    public static func canSend(_ text: String, pageShown: Bool, connected: Bool, sending: Bool) -> Bool {
        pageShown && connected && !sending && RemoteOneTimeCode.normalized(text) != nil
    }

    public static func outcome(_ response: RemoteResponse) -> Outcome {
        if response.ok { return .taken }
        switch response.error?.code {
        case .notAllowed?: return .notTaken
        case .requestNotFound?: return .gone
        default: return .retry(response.error)
        }
    }
}
