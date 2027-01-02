import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MailUnsubscribeRequest: Sendable {
    static let redirectLimit = 5
    static let body = Data(MailUnsubscribe.oneClickValue.utf8)

    var fetcher = PublicWebPageFetcher()
    var configuration: @Sendable () -> URLSessionConfiguration = { PublicWebPageFetcher.configuration }

    func mayPost(to url: URL?) -> Bool {
        url?.scheme?.lowercased() == "https" && fetcher.mayReach(url)
    }

    static func request(to url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(nil, forHTTPHeaderField: "Referer")
        return request
    }

    func send(to url: URL) async throws {
        let allowed = await Task.detached { mayPost(to: url) }.value
        guard allowed else { throw Self.refused }
        let load = MailUnsubscribeLoad(self)
        let session = URLSession(configuration: configuration(), delegate: load, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: Self.request(to: url))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                load.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    static var refused: MailFailure {
        MailFailure(kind: .unavailable, message: L10n.string("The unsubscribe address is not safe to use, so nothing was sent."))
    }

    static var moved: MailFailure {
        MailFailure(kind: .unavailable, message: L10n.string("The sender's server moved the request elsewhere, so it is not confirmed."))
    }

    static func answered(_ status: Int) -> MailFailure {
        MailFailure(kind: .unavailable, message: L10n.format("The sender's server did not accept it (%lld).", Int64(status)))
    }

    static func unreached(_ reason: String) -> MailFailure {
        MailFailure(kind: .unavailable, message: L10n.format("The sender's server could not be reached: %@", reason))
    }
}

final class MailUnsubscribeLoad: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let request: MailUnsubscribeRequest
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    private var status: Int?
    private var refusal: MailFailure?
    private var redirects = 0

    init(_ request: MailUnsubscribeRequest) { self.request = request }

    func start(_ continuation: CheckedContinuation<Void, any Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let count = lock.withLock { redirects += 1; return redirects }
        guard [307, 308].contains(response.statusCode), count <= MailUnsubscribeRequest.redirectLimit else {
            refuse(MailUnsubscribeRequest.moved)
            return completionHandler(nil)
        }
        guard let url = newRequest.url, request.mayPost(to: url) else {
            refuse(MailUnsubscribeRequest.refused)
            return completionHandler(nil)
        }
        completionHandler(MailUnsubscribeRequest.request(to: url))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        lock.withLock { status = (response as? HTTPURLResponse)?.statusCode }
        completionHandler(.cancel)
    }

    #if os(macOS)
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let reached = metrics.transactionMetrics.allSatisfy { transaction in
            guard transaction.resourceFetchType == .networkLoad, !transaction.isProxyConnection,
                  let address = transaction.remoteAddress else { return true }
            return TranscriptWebImageLoader.isPublic(address: address)
        }
        if !reached { refuse(MailUnsubscribeRequest.refused) }
    }
    #endif

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, result) = lock.withLock { () -> (CheckedContinuation<Void, any Error>?, Result<Void, any Error>) in
            defer { self.continuation = nil }
            if let refusal { return (self.continuation, .failure(refusal)) }
            if let status {
                return (self.continuation, (200..<300).contains(status) ? .success(())
                    : .failure(MailUnsubscribeRequest.answered(status)))
            }
            return (self.continuation, .failure(MailUnsubscribeRequest.unreached(error?.localizedDescription ?? "")))
        }
        continuation?.resume(with: result)
    }

    private func refuse(_ failure: MailFailure) {
        lock.withLock { if refusal == nil { refusal = failure } }
    }
}
