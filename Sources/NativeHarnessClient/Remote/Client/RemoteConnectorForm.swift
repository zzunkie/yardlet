import Foundation
import YardletRemote

struct RemoteConnectorForm {
    enum Authentication: String, CaseIterable { case automatic, token, client }

    static let customID = "custom"

    let reconnecting: ConnectorRecord?
    var selectedID: String?
    var auth: Authentication
    var name = ""
    var address = ""
    var token = ""
    var tokenHeader = ""
    var clientID = ""
    var clientSecret = ""
    var tenant = ""

    init(reconnecting: ConnectorRecord? = nil, presetID: String? = nil, authentication: Authentication? = nil) {
        self.reconnecting = reconnecting
        selectedID = presetID ?? reconnecting?.presetID ?? (reconnecting == nil ? nil : Self.customID)
        auth = authentication ?? (reconnecting?.usesRegisteredClient == true ? .client :
            reconnecting?.authorization == .token ? .token : .automatic)
    }

    static func supports(_ preset: ConnectorPreset) -> Bool {
        switch preset.signIn {
        case .oauth, .token, .registeredClient, .none, .googleAccount, .microsoftAccount: true
        case .macPermission, .localApp, .mailPassword, .appStoreConnectKey: false
        }
    }

    static func presets(matching query: String) -> [ConnectorPreset] {
        ConnectorPreset.all.filter { supports($0) && ConnectorSetupGuide.matches($0, query: query) }
    }

    static func method(for preset: ConnectorPreset) -> String {
        if preset.acceptsRegisteredClient { return L10n.string("Browser sign-in, token, or OAuth client") }
        return switch preset.signIn {
        case .oauth: L10n.string("Sign in with your browser")
        case .token: L10n.string("Access token or API key")
        case .registeredClient: L10n.string("Your own OAuth app")
        case .googleAccount, .microsoftAccount: L10n.string("Account sign-in")
        default: L10n.string("No sign-in")
        }
    }

    var preset: ConnectorPreset? { selectedID.flatMap(ConnectorPreset.preset(id:)) }
    var isCustom: Bool { selectedID == Self.customID }
    var isAccount: Bool { preset?.signIn == .googleAccount || preset?.signIn == .microsoftAccount }
    var asksForTenant: Bool { preset?.signIn == .microsoftAccount }
    var offersPersonalMode: Bool { preset?.localService.map(LocalConnectorService.googleDefaults.contains) == true }
    var choosesAuthentication: Bool { isCustom || preset?.acceptsRegisteredClient == true }

    var title: String {
        reconnecting?.name ?? preset?.name ?? L10n.string(isCustom ? "Custom connector" : "Add connector")
    }

    var showsToken: Bool {
        choosesAuthentication ? auth == .token : preset?.signIn == .token
    }

    var showsClient: Bool {
        isAccount || preset?.signIn == .registeredClient || (choosesAuthentication && auth == .client)
    }

    var mayOpenBrowser: Bool {
        guard !showsToken, preset?.signIn != ConnectorPreset.SignIn.none else { return false }
        return !(reconnecting?.authorization == .token && auth == .automatic)
    }

    func canConnect(existingID: String?) -> Bool {
        if showsToken, Self.value(tokenHeader) != nil, Self.value(token) == nil { return false }
        if showsClient, Self.value(clientSecret) != nil, Self.value(clientID) == nil { return false }
        if existingID != nil { return true }
        if isCustom {
            guard let url = Self.value(address).flatMap(URL.init(string:)),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host() != nil, url.user == nil, url.password == nil else { return false }
        }
        if showsToken, Self.value(token) == nil { return false }
        if showsClient, !isAccount, Self.value(clientID) == nil { return false }
        return selectedID != nil
    }

    func draft(existingID: String?) -> RemoteConnectorDraft? {
        let isNew = existingID == nil
        let draft = RemoteConnectorDraft(
            presetID: isNew ? preset?.id : nil,
            name: isNew && isCustom ? Self.value(name) : nil,
            serverURL: isNew && isCustom ? Self.value(address) : nil,
            token: showsToken ? Self.value(token) : nil,
            tokenHeader: showsToken && isCustom ? Self.value(tokenHeader) : nil,
            clientID: showsClient ? Self.value(clientID) : nil,
            clientSecret: showsClient ? Self.value(clientSecret) : nil,
            tenant: asksForTenant && !clientID.isEmpty ? Self.value(tenant) : nil)
        return isNew || draft.token != nil || draft.clientID != nil ? draft : nil
    }

    mutating func clearCredentials() {
        token = ""
        tokenHeader = ""
        clientID = ""
        clientSecret = ""
    }

    private static func value(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
