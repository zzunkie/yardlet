import Foundation

enum ConnectorSetupProgress {
    static let key = "YardletConnectorSetupOpened"

    static func decode(_ text: String) -> Set<ConnectorSetupAssistant.StepID> {
        Set(text.split(separator: ",").compactMap { ConnectorSetupAssistant.StepID(rawValue: String($0)) })
    }

    static func encode(_ steps: Set<ConnectorSetupAssistant.StepID>) -> String {
        steps.map(\.rawValue).sorted().joined(separator: ",")
    }

    static func marked(_ id: ConnectorSetupAssistant.StepID, in text: String) -> String {
        encode(decode(text).union([id]))
    }

    static func toggled(_ id: ConnectorSetupAssistant.StepID, in text: String) -> String {
        encode(decode(text).symmetricDifference([id]))
    }

    static func withoutMailSteps(_ text: String) -> String {
        encode(decode(text).subtracting(ConnectorSetupAssistant.mailServiceSteps))
    }
}
