import Foundation
import FoundationNetworking
import WinSDK

struct WindowsHTTPTransport: ConnectorHTTPTransport {
    var followsRedirects = true

    static func live(followsRedirects: Bool = true) -> WindowsHTTPTransport? {
        WindowsHTTP.shared == nil ? nil : WindowsHTTPTransport(followsRedirects: followsRedirects)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let other = other(for: request) { return try await other.send(request) }
        return try await answer(WindowsHTTPCall(request, redirects: followsRedirects ? 20 : 0, maximumBytes: nil))
    }

    func send(_ request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        if let other = other(for: request) { return try await other.send(request, maximumBytes: maximumBytes) }
        return try await answer(WindowsHTTPCall(request, redirects: 0, maximumBytes: maximumBytes))
    }

    func send(_ request: URLRequest,
              until isAnswered: @escaping @Sendable (HTTPURLResponse, Data) -> Bool) async throws -> (Data, HTTPURLResponse) {
        if let other = other(for: request) { return try await other.send(request, until: isAnswered) }
        return try await answer(WindowsHTTPCall(request, redirects: followsRedirects ? 20 : 0, maximumBytes: nil, isAnswered: isAnswered))
    }

    private static let following = URLSessionConnectorTransport()

    private func other(for request: URLRequest) -> (any ConnectorHTTPTransport)? {
        guard let url = request.url, !WindowsHTTPCall.goesDirect(url), WindowsHTTPCall.proxy == nil else { return nil }
        return followsRedirects ? Self.following : GoogleWorkspaceTransport()
    }

    private func answer(_ call: WindowsHTTPCall) async throws -> (Data, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                WindowsThread.start("yardlet request") { continuation.resume(with: Result { try call.run() }) }
            }
        } onCancel: {
            call.cancel()
        }
    }

    private static func proxySettings(in environment: [String: String]) -> (proxy: String?, exceptions: [Substring]) {
        let values = Dictionary(environment.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        let proxy = (values["https_proxy"] ?? values["all_proxy"]).flatMap { $0.isEmpty ? nil : $0 }
        return (proxy, (values["no_proxy"] ?? "").split { ", ;".contains($0) })
    }

    static func proxyHost(in environment: [String: String]) -> String? {
        proxySettings(in: environment).proxy.flatMap { URL(string: $0.contains("://") ? $0 : "http://" + $0)?.host() }
    }

    static func proxy(in environment: [String: String]) -> WindowsHTTP.Proxy? {
        let settings = proxySettings(in: environment)
        guard let text = settings.proxy else { return .system }
        guard let url = URL(string: text.contains("://") ? text : "http://" + text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host() else { return nil }
        var signIn: WindowsHTTP.ProxyKey?
        if let name = url.user(percentEncoded: false), !name.isEmpty {
            let password = url.password(percentEncoded: false) ?? ""
            guard (name + password).allSatisfy(\.isASCII) else { return nil }
            signIn = WindowsHTTP.ProxyKey(name: name, password: password)
        }
        let exceptions = settings.exceptions.flatMap { $0.hasPrefix(".") ? ["*\($0)"] : [String($0), "*.\($0)"] }
        let address = scheme == "https" ? "https://\(host):\(url.port ?? 443)" : "\(host):\(url.port ?? 1080)"
        return .named(address, exceptions: (["<local>"] + exceptions).joined(separator: ";"), signIn: signIn)
    }

    static func isExcepted(_ url: URL, in environment: [String: String]) -> Bool {
        let settings = proxySettings(in: environment), marks = CharacterSet(charactersIn: "[].")
        guard settings.proxy != nil, let host = url.host()?.lowercased().trimmingCharacters(in: marks) else { return false }
        if !host.contains("."), !host.contains(":") { return true }
        let port = String(url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443))
        return settings.exceptions.contains { entry in
            if entry == "*" { return true }
            var name = entry.lowercased()
            let parts = name.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 2 {
                guard parts[1] == port else { return false }
                name = String(parts[0])
            }
            name = String(name.drop { $0 == "*" }).trimmingCharacters(in: marks)
            return !name.isEmpty && (host == name || host.hasSuffix("." + name))
        }
    }

    static func goesDirect(_ url: URL) -> Bool {
        let host = (url.host() ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        return host == "localhost" || host == "::1" || host.hasPrefix("127.") || host.hasSuffix(".localhost")
    }

    static func redirected(_ request: URLRequest, status: Int, to place: String?) -> URLRequest? {
        guard [301, 302, 303, 307, 308].contains(status), let from = request.url, let place,
              let url = URL(string: place, relativeTo: from)?.absoluteURL, let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" && from.scheme?.lowercased() == "http" else { return nil }
        var next = request
        next.url = url
        let method = request.httpMethod ?? "GET"
        if status == 303 && method != "HEAD" || status < 303 && method == "POST" {
            next.httpMethod = "GET"
            next.httpBody = nil
            next.setValue(nil, forHTTPHeaderField: "Content-Type")
        }
        if origin(url) != origin(from) { next.setValue(nil, forHTTPHeaderField: "Authorization") }
        return next
    }

    private static func origin(_ url: URL) -> [String] {
        let scheme = url.scheme?.lowercased() ?? ""
        return [scheme, url.host()?.lowercased() ?? "", String(url.port ?? (scheme == "http" ? 80 : 443))]
    }

    static func headers(of request: URLRequest) -> String {
        (request.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value.split(whereSeparator: \.isNewline).joined(separator: " "))" }
            .joined(separator: "\r\n")
    }

    static func fields(in raw: String) -> [String: String] {
        raw.split(whereSeparator: \.isNewline).dropFirst().reduce(into: [:]) { fields, line in
            guard let colon = line.firstIndex(of: ":") else { return }
            let name = String(line[..<colon]), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let known = fields.keys.first { $0.caseInsensitiveCompare(name) == .orderedSame }
            fields[known ?? name] = known.flatMap { fields[$0] }.map { $0 + ", " + value } ?? value
        }
    }

    static func failure(_ code: DWORD, certificateFaults: DWORD = 0) -> URLError {
        if [12166, 12167, 12178, 12180].contains(code) {
            return URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: ProxySignIn.settingsWords])
        }
        let kind: URLError.Code = switch code {
        case 12002: .timedOut
        case 12005: .badURL
        case 12006: .unsupportedURL
        case 12007: .cannotFindHost
        case 12017: .cancelled
        case 12029: .cannotConnectToHost
        case 12030: .networkConnectionLost
        case 12152: .badServerResponse
        case 12175 where certificateFaults & WindowsHTTP.wrongDate != 0: .serverCertificateHasBadDate
        case 12044, 12157, 12175: .secureConnectionFailed
        default: .unknown
        }
        let words = WindowsErrorWords.of(code).map { "\($0) (\(code))" } ?? "WinHTTP \(code)"
        return URLError(kind, userInfo: [NSLocalizedDescriptionKey: words])
    }
}

private final class WindowsHTTPCall: @unchecked Sendable {
    private static let environment = ProcessInfo.processInfo.environment
    static let proxy = WindowsHTTPTransport.proxy(in: environment)
    nonisolated(unsafe) private static let outside = proxy.flatMap { WindowsHTTP.shared?.session(through: $0) }
    nonisolated(unsafe) private static let direct = WindowsHTTP.shared?.session()

    private let first: URLRequest
    private let redirects: Int
    private let maximumBytes: Int?
    private let isAnswered: (@Sendable (HTTPURLResponse, Data) -> Bool)?
    private let lock = NSLock()
    private var held: WindowsHTTP.Handle?
    private var isWaiting = false
    private var isCancelled = false

    init(_ request: URLRequest, redirects: Int, maximumBytes: Int?,
         isAnswered: (@Sendable (HTTPURLResponse, Data) -> Bool)? = nil) {
        first = request
        self.redirects = redirects
        self.maximumBytes = maximumBytes
        self.isAnswered = isAnswered
    }

    static func goesDirect(_ url: URL) -> Bool {
        WindowsHTTPTransport.goesDirect(url) || WindowsHTTPTransport.isExcepted(url, in: environment)
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            guard isWaiting, let held else { return }
            WindowsHTTP.shared?.close(held)
            self.held = nil
        }
    }

    func run() throws -> (Data, HTTPURLResponse) {
        var request = first, left = redirects
        while true {
            let (data, response) = try exchange(request)
            let place = response.value(forHTTPHeaderField: "Location")
            guard left > 0, let next = WindowsHTTPTransport.redirected(request, status: response.statusCode, to: place) else {
                return (data, response)
            }
            request = next
            left -= 1
        }
    }

    private func exchange(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, ["http", "https"].contains(url.scheme?.lowercased()) else { throw URLError(.unsupportedURL) }
        let isDirect = Self.goesDirect(url)
        guard isDirect || Self.proxy != nil else {
            throw URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: ProxySignIn.settingsWords])
        }
        guard let http = WindowsHTTP.shared, let session = isDirect ? Self.direct : Self.outside,
              let connection = http.connection(to: url, in: session) else { throw URLError(.badURL) }
        let content = request.httpBody ?? Data()
        let body = UnsafeMutableRawBufferPointer.allocate(byteCount: content.count, alignment: 1)
        content.copyBytes(to: body)
        defer { body.deallocate() }
        let faults = UnsafeMutablePointer<DWORD>.allocate(capacity: 1)
        faults.initialize(to: 0)
        defer { faults.deallocate() }
        defer { http.close(connection) }
        var signIn: WindowsHTTP.ProxyKey?
        if !isDirect, case let .named(_, _, key) = Self.proxy { signIn = key }
        guard let handle = http.request(url, method: request.httpMethod ?? "GET", on: connection, proxySignIn: signIn) else { throw URLError(.badURL) }
        guard http.prepare(handle, timeout: request.timeoutInterval) else {
            let failure = WindowsHTTPTransport.failure(GetLastError())
            http.close(handle)
            throw failure
        }
        http.noteCertificateFaults(of: handle)
        lock.withLock { held = handle }
        defer {
            lock.withLock {
                if let held { http.close(held) }
                held = nil
            }
        }
        try wait(certificateFaults: faults) {
            http.send(handle, headers: WindowsHTTPTransport.headers(of: request), body: UnsafeRawBufferPointer(body), certificateFaults: faults)
        }
        try wait { http.receive(handle) }
        guard let status = http.status(of: handle), let raw = http.header(.all, of: handle),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: WindowsHTTPTransport.fields(in: raw)) else {
            throw URLError(.badServerResponse)
        }
        guard status != 407 else {
            throw URLError(.userAuthenticationRequired, userInfo: [NSLocalizedDescriptionKey: ProxySignIn.words])
        }
        if let maximumBytes, response.expectedContentLength > Int64(maximumBytes) {
            throw ConnectorResponseLimit(maximumBytes: maximumBytes)
        }
        var data = Data(), piece = [UInt8](repeating: 0, count: 64 * 1_024), count = 0
        repeat {
            if let isAnswered, isAnswered(response, data) { return (data, response) }
            try wait {
                count = (isAnswered == nil ? http.read(handle, into: &piece) : http.readWhatCame(handle, into: &piece)) ?? -1
                return count >= 0
            }
            data.append(contentsOf: piece.prefix(count))
            if let maximumBytes, data.count > maximumBytes { throw ConnectorResponseLimit(maximumBytes: maximumBytes) }
        } while count > 0
        guard request.httpMethod == "HEAD" || status == 304 || Int64(data.count) >= response.expectedContentLength else {
            throw URLError(.networkConnectionLost)
        }
        return (data, response)
    }

    private func wait(certificateFaults: UnsafeMutablePointer<DWORD>? = nil, for work: () -> Bool) throws {
        try lock.withLock {
            guard !isCancelled else { throw URLError(.cancelled) }
            isWaiting = true
        }
        let isDone = work(), code = isDone ? 0 : GetLastError()
        let wasCancelled = lock.withLock {
            isWaiting = false
            return isCancelled
        }
        guard !wasCancelled else { throw URLError(.cancelled) }
        guard isDone else { throw WindowsHTTPTransport.failure(code, certificateFaults: certificateFaults?.pointee ?? 0) }
    }
}
