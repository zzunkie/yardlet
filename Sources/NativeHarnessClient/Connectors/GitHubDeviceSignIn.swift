import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import YardletAgentTools

enum GitHubDeviceSignIn {
    struct Endpoints: Equatable, Sendable {
        var deviceCode: URL
        var token: URL

        static let live = Endpoints(
            deviceCode: URL(string: "https://github.com/login/device/code")!,
            token: URL(string: "https://github.com/login/oauth/access_token")!
        )
    }

    static let scope = "repo read:org workflow"

    static let clientIDKey = "YardletGitHubOAuthClientID"

    static func clientID(from info: [String: Any]?) -> String? {
        let value = (info?[clientIDKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    struct DeviceCode: Equatable, Sendable {
        let deviceCode: String
        let userCode: String
        let verificationURI: URL
        let expiresIn: Int
        let interval: Int
    }

    enum Failure: Error, Equatable, LocalizedError {
        case denied
        case expired
        case deviceFlowDisabled
        case refused(String)

        var errorDescription: String? {
            switch self {
            case .denied: L10n.string("GitHub sign-in was cancelled.")
            case .expired: L10n.string("The GitHub code expired before it was entered. Connect again.")
            case .deviceFlowDisabled: L10n.string("Yardlet's GitHub app does not allow device sign-in.")
            case .refused(let detail): L10n.format("GitHub did not sign in: %@", detail)
            }
        }
    }

    static func requestCode(clientID: String, scope: String = scope, endpoints: Endpoints,
                            http: any ConnectorHTTPTransport) async throws -> DeviceCode {
        let body = try await post(endpoints.deviceCode, [("client_id", clientID), ("scope", scope)], http: http)
        if let error = body["error"]?.stringValue { throw failure(error, body) }
        guard let deviceCode = body["device_code"]?.stringValue,
              let userCode = body["user_code"]?.stringValue,
              let address = body["verification_uri"]?.stringValue, let verificationURI = URL(string: address)
        else {
            throw Failure.refused(L10n.string("GitHub's answer had no code."))
        }
        return DeviceCode(deviceCode: deviceCode, userCode: userCode, verificationURI: verificationURI,
                          expiresIn: int(body["expires_in"]) ?? 900, interval: max(int(body["interval"]) ?? 5, 1))
    }

    static func waitForToken(
        clientID: String,
        code: DeviceCode,
        endpoints: Endpoints,
        http: any ConnectorHTTPTransport,
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @Sendable () -> Date = { Date() }
    ) async throws -> ConnectorCredential {
        let deadline = now().addingTimeInterval(TimeInterval(code.expiresIn))
        var interval = code.interval
        while true {
            try await sleep(.seconds(interval))
            try Task.checkCancellation()
            guard now() < deadline else { throw Failure.expired }
            let body = try await post(endpoints.token, [
                ("client_id", clientID),
                ("device_code", code.deviceCode),
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
            ], http: http)
            if let token = body["access_token"]?.stringValue, !token.isEmpty {
                return ConnectorCredential(kind: .oauth, accessToken: token, scope: body["scope"]?.stringValue,
                                           clientID: clientID, tokenEndpoint: endpoints.token,
                                           tokenEndpointAuthMethod: "none")
            }
            switch body["error"]?.stringValue {
            case "authorization_pending":
                continue
            case "slow_down":
                interval = int(body["interval"]) ?? interval + 5
            case let error?:
                throw failure(error, body)
            case nil:
                throw Failure.refused(L10n.string("GitHub's answer had no token."))
            }
        }
    }

    private static func int(_ value: ToolJSON?) -> Int? {
        switch value {
        case .integer(let number)?: Int(number)
        case .number(let number)?: Int(saturating: number)
        default: nil
        }
    }

    private static func failure(_ error: String, _ body: ToolJSON) -> Failure {
        switch error {
        case "access_denied": .denied
        case "expired_token": .expired
        case "device_flow_disabled": .deviceFlowDisabled
        default: .refused(body["error_description"]?.stringValue ?? error)
        }
    }

    private static func post(_ url: URL, _ fields: [(String, String)], http: any ConnectorHTTPTransport) async throws -> ToolJSON {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(fields.map { "\(ConnectorOAuth.formEncode($0.0))=\(ConnectorOAuth.formEncode($0.1))" }
            .joined(separator: "&").utf8)
        let (data, response) = try await http.send(request)
        guard let body = try? JSONDecoder().decode(ToolJSON.self, from: data), case .object = body else {
            throw Failure.refused(L10n.format("HTTP %lld", Int64(response.statusCode)))
        }
        return body
    }
}
