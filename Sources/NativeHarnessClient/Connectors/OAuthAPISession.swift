import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

actor OAuthAPISession {
    enum Failure: Error, Equatable, LocalizedError {
        case signInRequired

        var errorDescription: String? { L10n.string("Sign in to this account again in Settings › Connectors.") }
    }

    private let id: UUID
    private let credentials: any ConnectorCredentialStoring
    nonisolated let http: any ConnectorHTTPTransport
    private let onInvalidGrant: (@Sendable () async -> Void)?
    private let now: @Sendable () -> Date
    private var credential: ConnectorCredential?
    private var loaded = false
    private var refreshing: Task<Void, Error>?

    init(id: UUID, credentials: any ConnectorCredentialStoring, http: any ConnectorHTTPTransport,
         now: @escaping @Sendable () -> Date, onInvalidGrant: (@Sendable () async -> Void)? = nil) {
        self.onInvalidGrant = onInvalidGrant
        self.id = id
        self.credentials = credentials
        self.http = http
        self.now = now
    }

    func use(_ credential: ConnectorCredential?) {
        self.credential = credential
        loaded = true
    }

    func send(maximumBytes: Int? = nil, progress: (@Sendable (Int) -> Void)? = nil,
              _ make: @Sendable () -> URLRequest) async throws -> (Data, HTTPURLResponse) {
        func attempt() async throws -> (Data, HTTPURLResponse) {
            let request = authorized(make())
            if let maximumBytes, let progress { return try await http.send(request, maximumBytes: maximumBytes, progress: progress) }
            if let maximumBytes { return try await http.send(request, maximumBytes: maximumBytes) }
            return try await http.send(request)
        }
        let used = try await accessToken()
        let first = try await attempt()
        guard first.1.statusCode == 401 else { return first }
        try await refresh(from: used)
        let second = try await attempt()
        if second.1.statusCode == 401 { throw Failure.signInRequired }
        return second
    }

    func accessToken() async throws -> String {
        if !loaded || credentials is GoogleGrantStore {
            credential = try credentials.load(id)
            loaded = true
        }
        guard let current = credential, current.kind == .oauth, !current.accessToken.isEmpty else {
            throw Failure.signInRequired
        }
        if current.needsRefresh(at: now()) { try await refresh(from: current.accessToken) }
        guard let token = credential?.accessToken else { throw Failure.signInRequired }
        return token
    }

    func refreshedAccessToken(replacing token: String) async throws -> String {
        try await refresh(from: token)
        guard let refreshed = credential?.accessToken else { throw Failure.signInRequired }
        return refreshed
    }

    private func authorized(_ request: URLRequest) -> URLRequest {
        var request = request
        if let token = credential?.accessToken { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func refresh(from staleToken: String?) async throws {
        if let current = credential?.accessToken, current != staleToken { return }
        let task: Task<Void, Error>
        if let refreshing {
            task = refreshing
        } else {
            guard let current = credential, current.refreshToken != nil else { throw Failure.signInRequired }
            task = Task {
                defer { refreshing = nil }
                try await renew(current)
            }
            refreshing = task
        }
        try await task.valueUnlessCancelled()
    }

    private func renew(_ original: ConnectorCredential) async throws {
        do {
            let refreshed = try await ConnectorOAuth.refresh(original, http: http, now: now())
            guard holds(original) else { return }
            if let store = credentials as? GoogleGrantStore {
                guard try store.replace(original, with: refreshed, for: id) else {
                    credential = nil
                    throw Failure.signInRequired
                }
            } else {
                switch Result(catching: { try credentials.load(id) }) {
                case .success(let stored) where stored?.refreshToken != original.refreshToken: break
                default: try? credentials.save(refreshed, for: id)
                }
            }
            credential = refreshed
        } catch ConnectorOAuthError.invalidGrant {
            guard holds(original) else { return }
            if let store = credentials as? GoogleGrantStore, store.purpose != .agent,
               try store.replace(original, with: nil, for: id) {
                credential = nil
                await onInvalidGrant?()
            }
            throw Failure.signInRequired
        } catch ConnectorOAuthError.tokenRequestFailed("no refresh token") {
            throw Failure.signInRequired
        }
    }

    private func holds(_ original: ConnectorCredential) -> Bool {
        credential?.accessToken == original.accessToken && credential?.refreshToken == original.refreshToken
    }
}
