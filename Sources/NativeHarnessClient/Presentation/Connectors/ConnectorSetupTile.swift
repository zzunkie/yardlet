import Foundation

struct ConnectorSetupTile: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var detail: String
    var status: String
    var isDone: Bool

    var action: String { isDone ? L10n.string("Open") : L10n.string("Set up…") }

    @MainActor
    static func all(in center: ConnectorCenter) -> [ConnectorSetupTile] {
        [
            ConnectorSetupTile(id: "gmail", name: "Google", detail: L10n.string("Gmail · Calendar · Drive"),
                               status: googleStatus(center), isDone: center.googleAccounts.contains(where: isConnected)),
            ConnectorSetupTile(id: "outlook-mail", name: "Microsoft 365", detail: L10n.string("Outlook · OneDrive · Teams"),
                               status: microsoftStatus(center),
                               isDone: center.canSignInWithMicrosoft && center.microsoftAccounts.contains(where: isConnected)),
            ConnectorSetupTile(id: "slack", name: "Slack", detail: L10n.string("From Yardlet's manifest"),
                               status: center.slackConnector.map { ConnectorSettingsState.make($0, in: center).word }
                                   ?? L10n.string("Not set up"),
                               isDone: center.slackConnector?.status == .connected),
            ConnectorSetupTile(id: "zoom-meetings", name: "Zoom", detail: L10n.string("Meetings · Chat · Docs"),
                               status: zoomStatus(center), isDone: center.zoomConnectors.contains { $0.status == .connected })
        ]
    }

    private static func isConnected(_ account: ConnectorCenter.ServiceAccount) -> Bool {
        account.services.contains { $0.status == .connected }
    }

    @MainActor
    private static func googleStatus(_ center: ConnectorCenter) -> String {
        let count = center.googleAccounts.count
        guard count == 0 else { return L10n.counted(count, "%lld Google account", "%lld Google accounts") }
        return center.googleAppClientID == nil ? L10n.string("Not set up") : L10n.string("App saved · no account yet")
    }

    @MainActor
    private static func microsoftStatus(_ center: ConnectorCenter) -> String {
        guard center.canSignInWithMicrosoft else { return L10n.string("Not set up") }
        let count = center.microsoftAccounts.count
        guard count == 0 else { return L10n.counted(count, "%lld Microsoft account", "%lld Microsoft accounts") }
        return center.microsoftApp == nil ? L10n.string("Sign in to start") : L10n.string("App saved · no account yet")
    }

    @MainActor
    private static func zoomStatus(_ center: ConnectorCenter) -> String {
        let count = center.zoomConnectors.count
        return count == 0 ? L10n.string("Not set up") : L10n.counted(count, "%lld product added", "%lld products added")
    }
}
