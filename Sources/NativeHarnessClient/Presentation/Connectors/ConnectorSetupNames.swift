import Foundation

struct GoogleClientDraft: Equatable {
    var id = ""
    var secret = ""
    var valid: Bool {
        ConnectorSetupAssistant.validateGoogleClientID(id).isValid
            && ConnectorSetupAssistant.validateGoogleSecret(secret).isValid
    }
}

extension LocalConnectorService {
    var shortName: String {
        switch self {
        case .gmail: "Gmail"
        case .googleCalendar, .outlookCalendar: "Calendar"
        case .googleDrive: "Drive"
        case .googleAnalytics: "Analytics"
        case .googleAds: "Ads"
        case .outlookMail: "Outlook"
        case .teams: "Teams"
        default: name
        }
    }
}

extension ConnectorSettingsState {
    var chipWord: String {
        switch self {
        case .connected: ""
        case .needsSignIn: L10n.string("Needs sign-in")
        case .error: L10n.string("Error")
        case .connecting, .waitingForBrowser: "…"
        case .notConnected: L10n.string("Not connected")
        }
    }
}
