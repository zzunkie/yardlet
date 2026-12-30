import Foundation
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

final class PublicWebPageFetcher: NSObject, WebPageFetching, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session = URLSession(configuration: Self.configuration, delegate: self, delegateQueue: nil)

    private static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        return configuration
    }

    func fetch(_ url: URL) async throws -> WebPageFetch {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("text/html,text/plain;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, let final = http.url else {
            throw EventWatchFailure.unavailable("The page did not answer.")
        }
        guard data.count <= EventWatchPolicy.pageBytes else {
            throw EventWatchFailure.unavailable("The page is too large to watch.")
        }
        return WebPageFetch(finalURL: final, status: http.statusCode, body: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(WebPageEventSource.publicAddress(request.url?.absoluteString) == nil ? nil : request)
    }
}
