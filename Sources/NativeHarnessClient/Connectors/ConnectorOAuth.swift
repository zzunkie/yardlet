import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import YardletAgentTools

struct OAuthAuthorizationServer: Equatable, Sendable {
    var issuer: String?
    var authorizationEndpoint: URL
    var tokenEndpoint: URL
    var registrationEndpoint: URL?
    var tokenEndpointAuthMethods: [String]?
}

struct OAuthPlan: Equatable, Sendable {
    var server: OAuthAuthorizationServer
    var resource: String?
    var scope: String?
}

struct ConnectorSignInConfirmation: Equatable, Sendable {
    var connector: String
    var serverHost: String
    var signInHost: String

    var title: String { L10n.format("Sign in through %@?", signInHost) }

    var message: String {
        L10n.format("“%1$@” is at %2$@ but asks you to sign in on %3$@. The access you allow there goes to %2$@. Continue only if you trust this server.",
                    connector, serverHost, signInHost)
    }
}

extension ConnectorSignInConfirmation {
    init?(connector: String, serverURL: URL, signInPage: URL) {
        let server = serverURL.host(percentEncoded: false)?.lowercased() ?? ""
        let signIn = signInPage.host(percentEncoded: false)?.lowercased() ?? ""
        if !server.isEmpty, !signIn.isEmpty, ConnectorOAuth.sameSite(server, signIn) { return nil }
        self.init(
            connector: connector,
            serverHost: server.isEmpty ? serverURL.absoluteString : server + (serverURL.port.map { ":\($0)" } ?? ""),
            signInHost: signIn.isEmpty ? signInPage.absoluteString : signIn
        )
    }
}

struct OAuthClient: Equatable, Sendable {
    var id: String
    var secret: String?
    var authMethod: String
}

enum ConnectorOAuthError: Error, Equatable, LocalizedError {
    case noAuthorizationServer
    case resourceMismatch(String)
    case noDynamicRegistration
    case registrationFailed(String)
    case authorizationDenied(String)
    case declined
    case stateMismatch
    case missingCode
    case tokenRequestFailed(String)
    case invalidGrant(String)
    case serverUnavailable(String)
    case timedOut
    case cannotOpenBrowser

    var errorDescription: String? {
        switch self {
        case .noAuthorizationServer:
            L10n.string("The server did not say where to sign in.")
        case .resourceMismatch(let resource):
            L10n.format("The server asked to sign in for another address (%@). Check the connector's server address.", resource)
        case .noDynamicRegistration:
            L10n.string("The server does not let apps register themselves. Connect with an OAuth client of your own or an access token.")
        case .registrationFailed(let detail):
            L10n.format("The server did not register Yardlet: %@", detail)
        case .authorizationDenied(let detail):
            L10n.format("Sign-in was not completed: %@", detail)
        case .declined:
            L10n.string("Sign-in was cancelled.")
        case .stateMismatch, .missingCode:
            L10n.string("The sign-in answer did not match the request. Try connecting again.")
        case .tokenRequestFailed(let detail):
            L10n.format("The server did not issue a token: %@", detail)
        case .invalidGrant(let detail):
            L10n.format("The sign-in is no longer valid: %@", detail)
        case .serverUnavailable(let detail):
            L10n.format("The sign-in server is not answering right now: %@", detail)
        case .timedOut:
            L10n.string("Sign-in did not finish in time.")
        case .cannotOpenBrowser:
            L10n.string("Yardlet could not open the browser to sign in.")
        }
    }
}

enum ConnectorOAuth {

    static func discover(
        serverURL: URL,
        challenge: BearerChallenge?,
        http: any ConnectorHTTPTransport
    ) async throws -> OAuthPlan {
        var resourceMetadata: ToolJSON?
        var failure: (any Error)?
        func read(_ url: URL) async -> ToolJSON? {
            do {
                return try await fetchJSON(url, http: http)
            } catch {
                failure = failure ?? error
                return nil
            }
        }
        for url in protectedResourceMetadataURLs(serverURL: serverURL, challenge: challenge) {
            if let metadata = await read(url), metadata["authorization_servers"] != nil || metadata["resource"] != nil {
                resourceMetadata = metadata
                failure = nil
                break
            }
        }
        let resource = resourceMetadata?["resource"]?.stringValue
        if let resource, !Self.resource(resource, covers: serverURL) {
            throw ConnectorOAuthError.resourceMismatch(resource)
        }
        let issuers = resourceMetadata?["authorization_servers"]?.arrayValue?.compactMap(\.stringValue)
            .compactMap(URL.init(string:)) ?? []
        let issuer = issuers.first ?? origin(of: serverURL)
        guard let issuer, let server = await authorizationServer(issuer: issuer, read: read) else {
            throw failure ?? ConnectorOAuthError.noAuthorizationServer
        }
        let scopes = resourceMetadata?["scopes_supported"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let scope = challenge?.scope ?? (scopes.isEmpty ? nil : scopes.joined(separator: " "))
        return OAuthPlan(
            server: server,
            resource: resource ?? canonicalResource(serverURL),
            scope: scope
        )
    }

    static func resource(_ resource: String, covers serverURL: URL) -> Bool {
        guard let named = URLComponents(string: resource),
              let server = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
              let scheme = named.scheme?.lowercased(), scheme == server.scheme?.lowercased(),
              let host = named.host?.lowercased(), !host.isEmpty, host == server.host?.lowercased(),
              port(named) == port(server)
        else { return false }
        func directory(_ path: String) -> String { path.hasSuffix("/") ? path : path + "/" }
        return directory(server.percentEncodedPath).hasPrefix(directory(named.percentEncodedPath))
    }

    static func sameSite(_ first: String, _ second: String) -> Bool {
        func normalized(_ host: String) -> String {
            var host = host.lowercased()
            while host.hasSuffix(".") { host.removeLast() }
            return host
        }
        let first = normalized(first), second = normalized(second)
        if first == second { return true }
        guard let site = site(of: first) else { return false }
        return site == self.site(of: second)
    }

    private static func site(of host: String) -> String? {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, !labels.contains(where: \.isEmpty), !host.contains(":"),
              !labels.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              !sharedHostingSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { return nil }
        let countryLevel = labels[labels.count - 1].count == 2 && commonSecondLevels.contains(labels[labels.count - 2])
        let count = countryLevel ? 3 : 2
        guard labels.count >= count else { return nil }
        return labels.suffix(count).joined(separator: ".")
    }

    private static let commonSecondLevels: Set<String> = ["ac", "co", "com", "edu", "go", "gov", "ne", "net", "or", "org"]

    private static let sharedHostingSuffixes = [
        "amazonaws.com", "appspot.com", "azurewebsites.net", "deno.dev", "firebaseapp.com", "fly.dev", "github.io",
        "herokuapp.com", "hf.space", "netlify.app", "ngrok-free.app", "ngrok.app", "ngrok.io", "onrender.com",
        "pages.dev", "railway.app", "run.app", "supabase.co", "trycloudflare.com", "vercel.app", "web.app", "workers.dev"
    ]

    private static func port(_ components: URLComponents) -> Int? {
        if let port = components.port { return port }
        switch components.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    static func protectedResourceMetadataURLs(serverURL: URL, challenge: BearerChallenge?) -> [URL] {
        var urls: [URL] = []
        if let named = challenge?.resourceMetadata { urls.append(named) }
        guard let origin = origin(of: serverURL) else { return urls }
        let path = serverURL.path(percentEncoded: true)
        let wellKnown = "/.well-known/oauth-protected-resource"
        if !path.isEmpty, path != "/", let url = URL(string: origin.absoluteString + wellKnown + path) { urls.append(url) }
        if let url = URL(string: origin.absoluteString + wellKnown) { urls.append(url) }
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }
    }

    static func authorizationServerMetadataURLs(issuer: URL) -> [URL] {
        guard let origin = origin(of: issuer) else { return [] }
        var path = issuer.path(percentEncoded: true)
        while path.hasSuffix("/") { path.removeLast() }
        let base = origin.absoluteString
        let strings = path.isEmpty
            ? ["\(base)/.well-known/oauth-authorization-server", "\(base)/.well-known/openid-configuration"]
            : ["\(base)/.well-known/oauth-authorization-server\(path)",
               "\(base)/.well-known/openid-configuration\(path)",
               "\(base)\(path)/.well-known/openid-configuration"]
        return strings.compactMap(URL.init(string:))
    }

    private static func authorizationServer(issuer: URL, read: (URL) async -> ToolJSON?) async -> OAuthAuthorizationServer? {
        for url in authorizationServerMetadataURLs(issuer: issuer) {
            guard let metadata = await read(url),
                  let authorization = metadata["authorization_endpoint"]?.stringValue.flatMap(URL.init(string:)),
                  isSignInPage(authorization),
                  let token = metadata["token_endpoint"]?.stringValue.flatMap(URL.init(string:))
            else { continue }
            return OAuthAuthorizationServer(
                issuer: metadata["issuer"]?.stringValue,
                authorizationEndpoint: authorization,
                tokenEndpoint: token,
                registrationEndpoint: metadata["registration_endpoint"]?.stringValue.flatMap(URL.init(string:)),
                tokenEndpointAuthMethods: metadata["token_endpoint_auth_methods_supported"]?.arrayValue?.compactMap(\.stringValue)
            )
        }
        return nil
    }

    static func isSignInPage(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        default: return false
        }
    }

    static func register(
        with server: OAuthAuthorizationServer,
        redirectURI: URL,
        http: any ConnectorHTTPTransport
    ) async throws -> OAuthClient {
        guard let endpoint = server.registrationEndpoint else { throw ConnectorOAuthError.noDynamicRegistration }
        let methods = server.tokenEndpointAuthMethods ?? ["none"]
        let requested = methods.contains("none") ? "none"
            : methods.contains("client_secret_post") ? "client_secret_post" : "client_secret_basic"
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(ToolJSON.object([
            "client_name": .string("Yardlet"),
            "redirect_uris": .array([.string(redirectURI.absoluteString)]),
            "grant_types": .array([.string("authorization_code"), .string("refresh_token")]),
            "response_types": .array([.string("code")]),
            "token_endpoint_auth_method": .string(requested)
        ]))
        let (data, response) = try await http.send(request)
        guard (200..<300).contains(response.statusCode),
              let body = try? JSONDecoder().decode(ToolJSON.self, from: data),
              let clientID = body["client_id"]?.stringValue
        else {
            throw ConnectorOAuthError.registrationFailed(oauthErrorText(data, status: response.statusCode))
        }
        let secret = body["client_secret"]?.stringValue
        let method = body["token_endpoint_auth_method"]?.stringValue ?? (secret == nil ? "none" : requested)
        return OAuthClient(id: clientID, secret: secret, authMethod: method)
    }

    static let registeredClientRedirectPort: UInt16 = 47823

    static var registeredClientRedirectURI: URL {
        URL(string: "http://127.0.0.1:\(registeredClientRedirectPort)/callback")!
    }

    static func registeredClient(id: String, secret: String?, server: OAuthAuthorizationServer) -> OAuthClient {
        guard let secret, !secret.isEmpty else { return OAuthClient(id: id, secret: nil, authMethod: "none") }
        let methods = server.tokenEndpointAuthMethods ?? []
        let method = methods.isEmpty || methods.contains("client_secret_post") ? "client_secret_post" : "client_secret_basic"
        return OAuthClient(id: id, secret: secret, authMethod: method)
    }

    static func authorizationURL(
        plan: OAuthPlan,
        client: OAuthClient,
        redirectURI: URL,
        state: String,
        codeChallenge: String,
        extraParameters: [String: String] = [:]
    ) -> URL {
        var components = URLComponents(url: plan.server.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var items = components.queryItems ?? []
        items += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: client.id),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]
        if let resource = plan.resource { items.append(URLQueryItem(name: "resource", value: resource)) }
        if let scope = plan.scope { items.append(URLQueryItem(name: "scope", value: scope)) }
        let taken = Set(items.map(\.name))
        items += extraParameters.sorted { $0.key < $1.key }.filter { !taken.contains($0.key) }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    static func code(fromCallback callback: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            if error == "client_user_mismatch" || value("error_description")?.contains("client_user_mismatch") == true {
                throw ConnectorOAuthError.authorizationDenied(L10n.string("Only the Google Account that created this Personal Mode client can sign in. Open Personal Mode with the account you want to connect and create a client for it."))
            }
            if error == "access_denied" { throw ConnectorOAuthError.declined }
            throw ConnectorOAuthError.authorizationDenied(value("error_description") ?? error)
        }
        guard value("state") == expectedState else { throw ConnectorOAuthError.stateMismatch }
        guard let code = value("code"), !code.isEmpty else { throw ConnectorOAuthError.missingCode }
        return code
    }

    static func exchange(
        code: String,
        verifier: String,
        plan: OAuthPlan,
        client: OAuthClient,
        redirectURI: URL,
        http: any ConnectorHTTPTransport,
        now: Date
    ) async throws -> ConnectorCredential {
        let base = ConnectorCredential(
            kind: .oauth,
            accessToken: "",
            scope: plan.scope,
            clientID: client.id,
            clientSecret: client.secret,
            tokenEndpoint: plan.server.tokenEndpoint,
            tokenEndpointAuthMethod: client.authMethod,
            resource: plan.resource
        )
        return try await tokenRequest(
            credential: base,
            fields: [
                ("grant_type", "authorization_code"),
                ("code", code),
                ("redirect_uri", redirectURI.absoluteString),
                ("code_verifier", verifier)
            ],
            http: http,
            now: now
        )
    }

    static func refresh(
        _ credential: ConnectorCredential,
        http: any ConnectorHTTPTransport,
        now: Date
    ) async throws -> ConnectorCredential {
        guard let refreshToken = credential.refreshToken else {
            throw ConnectorOAuthError.tokenRequestFailed("no refresh token")
        }
        var fields = [("grant_type", "refresh_token"), ("refresh_token", refreshToken)]
        if let scope = credential.refreshScope, !scope.isEmpty { fields.append(("scope", scope)) }
        return try await tokenRequest(credential: credential, fields: fields, http: http, now: now)
    }

    private static func tokenRequest(
        credential: ConnectorCredential,
        fields: [(String, String)],
        http: any ConnectorHTTPTransport,
        now: Date
    ) async throws -> ConnectorCredential {
        guard let endpoint = credential.tokenEndpoint, let clientID = credential.clientID else {
            throw ConnectorOAuthError.tokenRequestFailed("no token endpoint")
        }
        var form = fields
        if let resource = credential.resource { form.append(("resource", resource)) }
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch (credential.tokenEndpointAuthMethod, credential.clientSecret) {
        case ("client_secret_basic", let secret?):
            let pair = "\(formEncode(clientID)):\(formEncode(secret))"
            request.setValue("Basic \(Data(pair.utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        case ("client_secret_post", let secret?):
            form += [("client_id", clientID), ("client_secret", secret)]
        default:
            form.append(("client_id", clientID))
        }
        request.httpBody = Data(form.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&").utf8)
        let (data, response) = try await http.send(request)
        guard (200..<300).contains(response.statusCode),
              let body = try? JSONDecoder().decode(ToolJSON.self, from: data),
              let accessToken = body["access_token"]?.stringValue, !accessToken.isEmpty
        else {
            let code = (try? JSONDecoder().decode(ToolJSON.self, from: data))?["error"]?.stringValue
            if refusesGrant(status: response.statusCode, code: code) {
                throw ConnectorOAuthError.invalidGrant(oauthErrorText(data, status: response.statusCode))
            }
            if isTemporary(status: response.statusCode, code: code) {
                throw ConnectorOAuthError.serverUnavailable(oauthErrorText(data, status: response.statusCode))
            }
            throw ConnectorOAuthError.tokenRequestFailed(oauthErrorText(data, status: response.statusCode))
        }
        var issued = credential
        issued.accessToken = accessToken
        if let refreshToken = body["refresh_token"]?.stringValue { issued.refreshToken = refreshToken }
        issued.expiresAt = expiresIn(body["expires_in"]).map { now.addingTimeInterval($0) }
        if let scope = body["scope"]?.stringValue { issued.scope = scope }
        return issued
    }

    private static func expiresIn(_ value: ToolJSON?) -> TimeInterval? {
        switch value {
        case .integer(let seconds): TimeInterval(seconds)
        case .number(let seconds): seconds
        case .string(let text): TimeInterval(text)
        default: nil
        }
    }

    static func randomToken() -> String {
        var generator = SystemRandomNumberGenerator()
        var bytes = Data()
        for _ in 0..<4 { withUnsafeBytes(of: generator.next()) { bytes.append(contentsOf: $0) } }
        return base64URL(bytes)
    }

    static func codeChallenge(for verifier: String, sha256: (Data) -> Data) -> String {
        base64URL(sha256(Data(verifier.utf8)))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func canonicalResource(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        return components.url?.absoluteString ?? url.absoluteString
    }

    static func origin(of url: URL) -> URL? {
        guard let scheme = url.scheme, let host = url.host(percentEncoded: true) else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        return URL(string: "\(scheme)://\(host)\(port)")
    }

    private static let formAllowed = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    static func formEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? value
    }

    private static func fetchJSON(_ url: URL, http: any ConnectorHTTPTransport) async throws -> ToolJSON? {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(MCPHTTPClient.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        let (data, response) = try await http.send(request)
        guard response.statusCode == 200,
              let json = try? JSONDecoder().decode(ToolJSON.self, from: data), json.objectValue != nil
        else { return nil }
        return json
    }

    private static func oauthErrorText(_ data: Data, status: Int) -> String {
        if let body = try? JSONDecoder().decode(ToolJSON.self, from: data) {
            if let description = body["error_description"]?.stringValue { return description }
            if let error = body["error"]?.stringValue { return error }
        }
        let excerpt = MCPHTTPClient.excerpt(data)
        return excerpt.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(excerpt)"
    }

    private static let grantRefusalCodes: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_revoked", "token_expired", "invalid_auth", "account_inactive"
    ]

    private static func refusesGrant(status: Int, code: String?) -> Bool {
        guard let code, grantRefusalCodes.contains(code) else { return false }
        return (200..<300).contains(status) || ((400..<500).contains(status) && status != 408 && status != 429)
    }

    private static func isTemporary(status: Int, code: String?) -> Bool {
        status >= 500 || status == 429 || status == 408 || (200..<300).contains(status)
            || code == "temporarily_unavailable" || code == "server_error"
    }
}
