import Foundation

enum MicrosoftOAuth {
    struct BuiltInApp: Equatable, Sendable {
        let clientID: String

        static let clientIDKey = "YardletMicrosoftOAuthClientID"

        static func from(info: [String: Any]?) -> BuiltInApp? {
            let id = (info?[clientIDKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id, !id.isEmpty else { return nil }
            return BuiltInApp(clientID: id)
        }
    }

    struct App: Codable, Equatable, Sendable {
        var clientID: String
        var tenant: String

        init(clientID: String, tenant: String?) {
            self.clientID = clientID
            let tenant = tenant?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.tenant = tenant.isEmpty ? MicrosoftOAuth.commonTenant : tenant
        }
    }

    static let commonTenant = "common"

    struct Endpoints: Equatable, Sendable {
        var login: URL
        var graph: URL

        static let live = Endpoints(
            login: URL(string: "https://login.microsoftonline.com/")!,
            graph: URL(string: "https://graph.microsoft.com/v1.0/")!
        )

        func authorization(tenant: String) -> URL {
            login.appending(path: "\(tenant)/oauth2/v2.0/authorize")
        }

        func token(tenant: String) -> URL {
            login.appending(path: "\(tenant)/oauth2/v2.0/token")
        }

        func address(for service: LocalConnectorService) -> URL {
            switch service {
            case .outlookMail: graph.appending(path: "me/messages")
            case .outlookCalendar: graph.appending(path: "me/calendars")
            case .oneDrive: graph.appending(path: "me/drive")
            case .teams: graph.appending(path: "me/chats")
            default: service.address
            }
        }
    }

    static let baseScopes = ["offline_access", "User.Read"]

    static func scope(for services: some Sequence<LocalConnectorService>) -> String {
        let wanted = Set(services)
        let permissions = LocalConnectorService.microsoft.filter(wanted.contains).flatMap(\.scopes)
        var seen = Set<String>()
        return (baseScopes + permissions).filter { seen.insert($0.lowercased()).inserted }.joined(separator: " ")
    }

    static func grantedServices(_ granted: String?, of services: some Sequence<LocalConnectorService>)
        -> Set<LocalConnectorService> {
        guard let granted else { return Set(services) }
        let have = Set(granted.split(separator: " ").map { permission($0) })
        return Set(services.filter { service in service.scopes.allSatisfy { have.contains(permission($0)) } })
    }

    private static func permission(_ text: some StringProtocol) -> String {
        var name = text.lowercased()
        if name.hasPrefix("https://graph.microsoft.com/") { name.removeFirst("https://graph.microsoft.com/".count) }
        return name
    }

    static func authorizationServer(_ endpoints: Endpoints, tenant: String) -> OAuthAuthorizationServer {
        OAuthAuthorizationServer(
            issuer: endpoints.login.appending(path: "\(tenant)/v2.0").absoluteString,
            authorizationEndpoint: endpoints.authorization(tenant: tenant),
            tokenEndpoint: endpoints.token(tenant: tenant),
            registrationEndpoint: nil,
            tokenEndpointAuthMethods: ["none"]
        )
    }

    static func plan(scope: String, endpoints: Endpoints, tenant: String) -> OAuthPlan {
        OAuthPlan(server: authorizationServer(endpoints, tenant: tenant), resource: nil, scope: scope)
    }

    static func authorizationParameters(account: String?) -> [String: String] {
        if let account, !account.isEmpty { return ["login_hint": account] }
        return ["prompt": "select_account"]
    }
}

enum MicrosoftSignInError: Error, Equatable, LocalizedError {
    case noApp
    case scopeNotGranted(String)
    case noRefreshToken

    static func scopeNotGranted(_ services: [LocalConnectorService]) -> MicrosoftSignInError {
        .scopeNotGranted(services.map(\.name).formatted(.list(type: .and)))
    }

    var errorDescription: String? {
        switch self {
        case .noApp:
            L10n.string("Save your Microsoft app first: Settings → Connectors → Set up Microsoft 365.")
        case .scopeNotGranted(let services):
            L10n.format("Microsoft did not grant access to %@. Connect again and allow it.", services)
        case .noRefreshToken:
            L10n.string("Microsoft did not issue a lasting sign-in. Connect again.")
        }
    }
}
