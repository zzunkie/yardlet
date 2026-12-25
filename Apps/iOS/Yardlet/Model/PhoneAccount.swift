import AuthenticationServices
import Foundation
import Observation
import UIKit
import YardletRemote

@MainActor
@Observable
final class PhoneAccount {
    private(set) var providers: [String] = []
    private(set) var account: RemoteAccountClient.Account?
    private(set) var macs: [RemoteAccountClient.Mac]?
    private(set) var isSigningIn = false
    private(set) var isLoading = false
    private(set) var isDeleting = false
    var error: String?
    var deletionError: String?

    let relayURL: URL?
    @ObservationIgnored private let client: RemoteAccountClient?

    private static let tokenService = "com.zzunkie.yardlet.remote.account"
    private static let tokenAccount = "token"
    private static let accountKey = "account"

    init() {
        relayURL = Self.configuredRelay
        client = relayURL.map { RemoteAccountClient(baseURL: $0) }
        account = UserDefaults.standard.data(forKey: Self.accountKey)
            .flatMap { try? JSONDecoder().decode(RemoteAccountClient.Account.self, from: $0) }
        if account != nil, token == nil { keep(nil) }
    }

    static var configuredRelay: URL? {
        #if DEBUG
        if let text = UserDefaults.standard.string(forKey: "relayURL") { return URL(string: text) }
        #endif
        return (Bundle.main.object(forInfoDictionaryKey: "YardletRelayURL") as? String).flatMap(URL.init(string:))
    }

    private var token: String? {
        Keychain.read(service: Self.tokenService, account: Self.tokenAccount).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func providerName(_ provider: String) -> String {
        switch provider {
        case "github": "GitHub"
        case "google": "Google"
        default: provider
        }
    }

    var name: String? {
        account.map { [Self.providerName($0.provider), $0.name].compactMap { $0 }.joined(separator: " · ") }
    }

    func refreshProviders() async {
        guard let client, let providers = try? await client.providers() else { return }
        self.providers = providers
    }

    func signIn(with provider: String, authenticate: (URL, String) async throws -> URL) async -> Bool {
        guard let client, !isSigningIn else { return false }
        isSigningIn = true
        error = nil
        defer { isSigningIn = false }
        let pkce = RemoteAccountClient.PKCE()
        let state = RemoteEncoding.base64url(Data(RemoteRandom.bytes(16)))
        guard let url = client.startURL(provider: provider, pkce: pkce, state: state) else { return false }
        do {
            let callback = try await authenticate(url, RemoteAccountClient.callbackScheme)
            guard let code = RemoteAccountClient.code(from: callback, state: state) else {
                error = String(localized: "The sign-in didn't finish. Try again.")
                return false
            }
            let (token, account) = try await client.exchange(code: code, pkce: pkce, deviceName: UIDevice.current.name)
            guard Keychain.write(Data(token.utf8), service: Self.tokenService, account: Self.tokenAccount) else {
                try? await client.logout(token: token)
                error = String(localized: "Couldn't keep the sign-in on this iPhone. Try again.")
                return false
            }
            keep(account)
            macs = nil
            await loadMacs()
            return true
        } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
            return false
        } catch is CancellationError {
            return false
        } catch is RemoteAccountClient.Failure {
            error = String(localized: "The sign-in didn't finish. Try again.")
            return false
        } catch {
            self.error = String(localized: "Can't reach the Yardlet server. Check your connection and try again.")
            return false
        }
    }

    func loadMacs() async {
        guard let client, !isLoading else { return }
        guard let token else {
            forget()
            error = String(localized: "Your sign-in ended. Sign in again.")
            return
        }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let current = try await client.account(token: token)
            guard token == self.token else { return }
            macs = current.macs ?? []
            keep(current)
        } catch let failure as RemoteAccountClient.Failure where failure.isUnauthorized {
            guard token == self.token else { return }
            forget()
            error = String(localized: "Your sign-in ended. Sign in again.")
        } catch {
            guard token == self.token else { return }
            self.error = String(localized: "Can't reach the Yardlet server. Check your connection and try again.")
        }
    }

    func deleteAccount() async -> Bool {
        guard let client, !isDeleting else { return false }
        isDeleting = true
        deletionError = nil
        defer { isDeleting = false }
        do {
            if let token { try await client.deleteAccount(token: token) }
        } catch let failure as RemoteAccountClient.Failure {
            guard failure.isUnauthorized else {
                deletionError = String(localized: "Couldn't delete the account. Try again.")
                return false
            }
        } catch {
            deletionError = String(localized: "Can't reach the Yardlet server to delete your account. Check your connection and try again.")
            return false
        }
        forget()
        error = nil
        return true
    }

    func signOut() async {
        if let client, let token { try? await client.logout(token: token) }
        forget()
        error = nil
    }

    private func forget() {
        Keychain.delete(service: Self.tokenService, account: Self.tokenAccount)
        keep(nil)
        macs = nil
    }

    private func keep(_ account: RemoteAccountClient.Account?) {
        var kept = account
        kept?.macs = nil
        self.account = kept
        if let kept, let data = try? JSONEncoder().encode(kept) {
            UserDefaults.standard.set(data, forKey: Self.accountKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.accountKey)
        }
    }
}
