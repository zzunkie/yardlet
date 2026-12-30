import Foundation
import YardletRemote
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct WebPageFetch: Equatable, Sendable {
    var finalURL: URL
    var status: Int
    var body: Data
}

protocol WebPageFetching: Sendable {
    func fetch(_ url: URL) async throws -> WebPageFetch
}

struct WebPageEventSource: EventWatchSource {
    let fetcher: any WebPageFetching

    static func publicAddress(_ text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, BotWebRules.mayOpen(text) else { return nil }
        return url
    }

    func check(_ spec: EventWatchSpec, mark: String?, now: Date) async throws -> EventWatchCheck {
        guard let url = Self.publicAddress(spec.url) else {
            throw EventWatchFailure.refused("Only pages on the public web can be watched.")
        }
        let page = try await fetcher.fetch(url)
        guard Self.publicAddress(page.finalURL.absoluteString) != nil else {
            throw EventWatchFailure.refused("The page moved to an address outside the public web.")
        }
        guard (200..<300).contains(page.status) else {
            throw EventWatchFailure.unavailable("The page answered \(page.status).")
        }
        let digest = BotContentHash.of(Self.visibleText(String(decoding: page.body, as: UTF8.self)))
        return EventWatchCheck(items: [EventWatchItem(fingerprint: "web:\(url.absoluteString):\(digest)",
                                                      title: "The page changed", detail: url.absoluteString,
                                                      occurredAt: now, link: url.absoluteString)],
                               mark: digest)
    }

    static func visibleText(_ html: String) -> String {
        var text = html
        for pattern in [#"(?is)<script\b.*?</script>"#, #"(?is)<style\b.*?</style>"#, #"(?is)<!--.*?-->"#,
                        #"(?s)<[^>]*>"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}

struct PublicWebPageFetcher: WebPageFetching {
    typealias ResolvesPublicly = @Sendable (_ host: String) -> Bool

    let resolvesPublicly: ResolvesPublicly

    init(resolvesPublicly: @escaping ResolvesPublicly = PublicWebPageFetcher.hostResolvesPublicly) {
        self.resolvesPublicly = resolvesPublicly
    }

    @Sendable static func hostResolvesPublicly(_ host: String) -> Bool {
        if RemoteAddressSelection.numbers(of: host) != nil { return TranscriptWebImageLoader.isPublic(address: host) }
        let addresses = RemoteAddressSelection.resolvedAddresses(of: host)
        return !addresses.isEmpty && addresses.allSatisfy(TranscriptWebImageLoader.isPublic(address:))
    }

    func mayReach(_ url: URL?) -> Bool {
        guard let url, WebPageEventSource.publicAddress(url.absoluteString) != nil,
              let host = url.host(percentEncoded: false)?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              !host.isEmpty else { return false }
        return resolvesPublicly(host)
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        return configuration
    }

    func fetch(_ url: URL) async throws -> WebPageFetch {
        guard mayReach(url) else { throw EventWatchFailure.refused("Only pages on the public web can be watched.") }
        let load = WebPageLoad(fetcher: self, limit: EventWatchPolicy.pageBytes)
        let session = URLSession(configuration: Self.configuration, delegate: load, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("text/html,text/plain;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                load.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

final class WebPageLoad: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let fetcher: PublicWebPageFetcher
    private let limit: Int
    private let lock = NSLock()
    private var continuation: CheckedContinuation<WebPageFetch, any Error>?
    private var response: HTTPURLResponse?
    private var data = Data()
    private var refusal: EventWatchFailure?

    init(fetcher: PublicWebPageFetcher, limit: Int) {
        self.fetcher = fetcher
        self.limit = limit
    }

    func start(_ continuation: CheckedContinuation<WebPageFetch, any Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            refuse(.unavailable("The page did not answer."))
            return completionHandler(.cancel)
        }
        guard http.expectedContentLength <= Int64(limit) else {
            refuse(.unavailable("The page is too large to watch."))
            return completionHandler(.cancel)
        }
        lock.withLock { self.response = http }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = lock.withLock {
            guard refusal == nil else { return true }
            guard data.count <= limit - self.data.count else {
                refusal = .unavailable("The page is too large to watch.")
                return true
            }
            self.data.append(data)
            return false
        }
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard fetcher.mayReach(request.url) else {
            refuse(.refused("The page moved to an address outside the public web."))
            return completionHandler(nil)
        }
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Referer")
        request.httpShouldHandleCookies = false
        completionHandler(request)
    }

    #if os(macOS)
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let reached = metrics.transactionMetrics.allSatisfy { transaction in
            guard transaction.resourceFetchType == .networkLoad, !transaction.isProxyConnection else { return true }
            return transaction.remoteAddress.map(TranscriptWebImageLoader.isPublic(address:)) ?? false
        }
        if !reached { refuse(.refused("The page was served from an address outside the public web.")) }
    }
    #endif

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, result) = lock.withLock { () -> (CheckedContinuation<WebPageFetch, any Error>?,
                                                             Result<WebPageFetch, any Error>) in
            defer { self.continuation = nil }
            if let refusal { return (self.continuation, .failure(refusal)) }
            if let error { return (self.continuation, .failure(EventWatchFailure.unavailable(error.localizedDescription))) }
            guard let response, let final = response.url else {
                return (self.continuation, .failure(EventWatchFailure.unavailable("The page did not answer.")))
            }
            return (self.continuation, .success(WebPageFetch(finalURL: final, status: response.statusCode, body: data)))
        }
        continuation?.resume(with: result)
    }

    private func refuse(_ failure: EventWatchFailure) {
        lock.withLock { if refusal == nil { refusal = failure } }
    }
}
