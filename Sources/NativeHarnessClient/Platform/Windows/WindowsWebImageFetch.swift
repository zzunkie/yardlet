import Foundation
import WinSDK

extension TranscriptWebImages {
    convenience init() {
        self.init(fetch: { await WindowsWebImageFetch.load($0) })
    }
}

extension TranscriptWebImageLoader {
    static func isAllowed(_ url: URL) -> Bool {
        guard host(url) != nil, let name = URLComponents(url: url, resolvingAgainstBaseURL: true)?.encodedHost else { return false }
        return resolvesPublicly(name.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
    }

    static func resolvesPublicly(_ host: String) -> Bool {
        guard WindowsSockets.isStarted else { return false }
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &list) == 0, let first = list else { return false }
        defer { freeaddrinfo(first) }
        return sequence(first: first, next: { $0.pointee.ai_next }).allSatisfy { entry in
            guard let address = entry.pointee.ai_addr else { return false }
            return WindowsSockets.numericHost(address, length: Int32(entry.pointee.ai_addrlen)).map(isPublic(address:)) ?? false
        }
    }
}

enum WindowsWebImageFetch {
    private static let limit: Duration = .seconds(30)
    private static let maximumRedirects = 10

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var isStopped = false
        private let end = ContinuousClock.now + WindowsWebImageFetch.limit

        func now() { lock.withLock { isStopped = true } }
        var isOver: Bool { lock.withLock { isStopped } || ContinuousClock.now > end }
    }

    static func load(_ url: URL) async -> Data? {
        let stop = Stop()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let thread = Thread { continuation.resume(returning: follow(url, until: stop)) }
                thread.name = "yardlet web image"
                thread.start()
            }
        } onCancel: {
            stop.now()
        }
    }

    private static func follow(_ first: URL, until stop: Stop) -> Data? {
        guard let http = WindowsHTTP.shared else { return nil }
        let proxy = namedProxy(in: ProcessInfo.processInfo.environment, of: http)
        guard let session = http.session(through: proxy.map { .named($0, exceptions: "") } ?? .none) else { return nil }
        defer { http.close(session) }
        var url = first
        for _ in 0...maximumRedirects {
            guard !stop.isOver, TranscriptWebImageLoader.isAllowed(url), let connection = http.connection(to: url, in: session)
            else { return nil }
            defer { http.close(connection) }
            guard let request = http.request(url, on: connection) else { return nil }
            defer { http.close(request) }
            guard http.send(request),
                  proxy != nil || http.peer(of: request).map(TranscriptWebImageLoader.isPublic(address:)) == true,
                  let status = http.status(of: request) else { return nil }
            if [301, 302, 303, 307, 308].contains(status) {
                guard let place = http.header(.location, of: request),
                      let next = URL(string: place, relativeTo: url)?.absoluteURL else { return nil }
                url = next
                continue
            }
            let type = http.header(.contentType, of: request)?.split(separator: ";").first
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (200..<300).contains(status), TranscriptWebImageLoader.isImage(type: type) else { return nil }
            return http.body(of: request, limit: TranscriptWebImageLoader.maximumBytes) { stop.isOver }
        }
        return nil
    }

    private static func namedProxy(in environment: [String: String], of http: WindowsHTTP) -> String? {
        switch WindowsHTTPTransport.proxy(in: environment) {
        case let .named(address, _): address
        case .system: http.userProxy().flatMap(secureProxy(in:))
        default: nil
        }
    }

    static func secureProxy(in list: String) -> String? {
        let entries = list.split { "; ".contains($0) }.map { $0.lowercased() }
        let entry = entries.first { $0.hasPrefix("https=") }?.dropFirst(6) ?? entries.first { !$0.contains("=") }?[...]
        guard let entry, !entry.isEmpty else { return nil }
        return String(entry.hasPrefix("http://") ? entry.dropFirst(7) : entry)
    }
}

enum WindowsSockets {
    static let isStarted: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()

    static func numericHost(_ address: UnsafePointer<sockaddr>, length: Int32) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, length, &host, DWORD(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
