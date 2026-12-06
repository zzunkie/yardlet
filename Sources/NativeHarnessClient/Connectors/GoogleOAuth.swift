import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum GoogleOAuth {
    static let personalModeURL = URL(string: "https://console.cloud.google.com/auth/overview/personal?apis=ws,wsmcp&clientType=desktop&isAgent=true")!

    struct BuiltInApp: Equatable, Sendable {
        let clientID: String
        let clientSecret: String?

        static let clientIDKey = "YardletGoogleOAuthClientID"
        static let clientSecretKey = "YardletGoogleOAuthClientSecret"

        static let services: [LocalConnectorService] = [.googleCalendar]

        static func from(info: [String: Any]?) -> BuiltInApp? {
            func value(_ key: String) -> String? {
                let text = (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return text?.isEmpty == false ? text : nil
            }
            guard let id = value(clientIDKey) else { return nil }
            return BuiltInApp(clientID: id, clientSecret: value(clientSecretKey))
        }
    }

    struct Endpoints: Equatable, Sendable {
        var authorization: URL
        var token: URL
        var gmailAPI: URL
        var calendarAPI: URL = Endpoints.liveCalendar
        var driveAPI: URL = Endpoints.liveDrive
        var analyticsAdminAPI: URL = Endpoints.liveAnalyticsAdmin
        var analyticsDataAPI: URL = Endpoints.liveAnalyticsData
        var adsAPI: URL = Endpoints.liveAds
        var userInfo: URL = Endpoints.liveUserInfo

        private static let liveCalendar = URL(string: "https://www.googleapis.com/calendar/v3/")!
        private static let liveDrive = URL(string: "https://www.googleapis.com/drive/v3/")!
        private static let liveAnalyticsAdmin = URL(string: "https://analyticsadmin.googleapis.com/v1beta/")!
        private static let liveAnalyticsData = URL(string: "https://analyticsdata.googleapis.com/v1beta/")!
        private static let liveAds = URL(string: "https://googleads.googleapis.com/v26/")!
        private static let liveUserInfo = URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!

        static let live = Endpoints(
            authorization: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            token: URL(string: "https://oauth2.googleapis.com/token")!,
            gmailAPI: URL(string: "https://gmail.googleapis.com/gmail/v1/")!
        )

        func base(for service: LocalConnectorService) -> URL {
            switch service {
            case .gmail: GoogleWorkspaceEndpoint.gmail.url
            case .googleCalendar: GoogleWorkspaceEndpoint.calendar.url
            case .googleDrive: GoogleWorkspaceEndpoint.drive.url
            case .googleAnalytics: analyticsAdminAPI
            case .googleAds: adsAPI
            default: service.address
            }
        }
    }

    static func workspaceScopes(for service: LocalConnectorService) -> [String] {
        let names: [String] = switch service {
        case .gmail: ["gmail.modify", "gmail.settings.basic"]
        case .googleCalendar: ["calendar.calendarlist.readonly", "calendar.events", "calendar.events.freebusy"]
        case .googleDrive: ["drive", "documents", "spreadsheets", "presentations"]
        default: []
        }
        return names.map { "https://www.googleapis.com/auth/" + $0 }
    }

    static let mailboxScope = "https://www.googleapis.com/auth/gmail.modify"

    static let emailScope = "https://www.googleapis.com/auth/userinfo.email"

    static var calendarUIScope: String { (["openid", emailScope] + LocalConnectorService.googleCalendar.scopes).joined(separator: " ") }

    static func scope(for services: some Sequence<LocalConnectorService>) -> String {
        let wanted = Set(services)
        var seen = Set<String>()
        return LocalConnectorService.google.filter(wanted.contains).flatMap(\.scopes)
            .filter { seen.insert($0).inserted }.joined(separator: " ")
    }

    static func services(_ services: some Sequence<LocalConnectorService>, clientID: String?,
                         builtIn: BuiltInApp?) -> [LocalConnectorService] {
        guard let builtIn, clientID == builtIn.clientID else { return Array(services) }
        return services.filter(BuiltInApp.services.contains)
    }

    static func grantedServices(_ granted: String?, of services: some Sequence<LocalConnectorService>)
        -> Set<LocalConnectorService> {
        Set(services.filter { grants(granted, all: $0.scopes.joined(separator: " ")) })
    }

    static let appCredentialID = UUID(uuidString: "6A0F1C2E-9B4D-4E7A-A1C3-5D8E2F7B9C40")!

    static func authorizationServer(_ endpoints: Endpoints) -> OAuthAuthorizationServer {
        OAuthAuthorizationServer(
            issuer: "https://accounts.google.com",
            authorizationEndpoint: endpoints.authorization,
            tokenEndpoint: endpoints.token,
            registrationEndpoint: nil,
            tokenEndpointAuthMethods: ["client_secret_post", "client_secret_basic"]
        )
    }

    static func plan(scope: String, endpoints: Endpoints) -> OAuthPlan {
        OAuthPlan(server: authorizationServer(endpoints), resource: nil, scope: scope)
    }

    static func authorizationParameters(account: String?) -> [String: String] {
        var parameters = ["access_type": "offline", "include_granted_scopes": "true"]
        if let account, !account.isEmpty {
            parameters["prompt"] = "consent"
            parameters["login_hint"] = account
        } else {
            parameters["prompt"] = "select_account consent"
        }
        return parameters
    }

    static func grants(_ granted: String?, all requested: String) -> Bool {
        guard let granted else { return true }
        let have = Set(granted.split(separator: " ").map(String.init))
        return requested.split(separator: " ").allSatisfy { have.contains(String($0)) }
    }
}

enum GoogleSignInError: Error, Equatable, LocalizedError {
    case noApp
    case scopeNotGranted(String)
    case noRefreshToken
    case needsOwnApp(String)

    static func scopeNotGranted(_ services: [LocalConnectorService]) -> GoogleSignInError {
        .scopeNotGranted(services.map(\.name).formatted(.list(type: .and)))
    }

    static func needsOwnApp(_ services: [LocalConnectorService]) -> GoogleSignInError {
        .needsOwnApp(services.map(\.name).formatted(.list(type: .and)))
    }

    var errorDescription: String? {
        switch self {
        case .noApp:
            L10n.string("Save your Google OAuth app first: Settings → Connectors → Set up Google.")
        case .scopeNotGranted(let services):
            L10n.format("Google did not grant access to %@. Connect again and allow it.", services)
        case .noRefreshToken:
            L10n.string("Google did not issue a lasting sign-in. Connect again.")
        case .needsOwnApp(let services):
            L10n.format("Yardlet's Google app does not sign in for %@. Save a Google OAuth app of your own, then reconnect this account.",
                        services)
        }
    }
}
