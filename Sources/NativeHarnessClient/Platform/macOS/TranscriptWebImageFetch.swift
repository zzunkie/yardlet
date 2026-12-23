import Foundation

extension TranscriptWebImages {
    convenience init() {
        TranscriptMemoryImages.shared.whenForgotten { TranscriptImageThumbnails.shared.forget($0) }
        self.init(fetch: { await TranscriptWebImageLoader.load($0) })
    }
}

extension TranscriptWebImageLoader {
    @concurrent static func load(_ url: URL) async -> Data? {
        guard isAllowed(url) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpAdditionalHeaders = ["Accept": accepted]
        let fetch = Fetch()
        let session = URLSession(configuration: configuration, delegate: fetch, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                fetch.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    static func isAllowed(_ url: URL) -> Bool {
        host(url).map(resolvesPublicly) ?? false
    }

    static func resolvesPublicly(_ host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &list) == 0, let first = list else { return false }
        defer { freeaddrinfo(list) }
        var found = false
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            guard let address = current.pointee.ai_addr, let text = numericHost(address, length: current.pointee.ai_addrlen),
                  isPublic(address: text) else { return false }
            found = true
            entry = current.pointee.ai_next
        }
        return found
    }

    private static func numericHost(_ address: UnsafeMutablePointer<sockaddr>, length: socklen_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Data?, Never>?
        private var data = Data()
        private var refused = false
        private var reachedOnlyPublicAddresses = true

        func start(_ continuation: CheckedContinuation<Data?, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  TranscriptWebImageLoader.isImage(type: http.mimeType),
                  http.expectedContentLength <= Int64(TranscriptWebImageLoader.maximumBytes) else {
                lock.withLock { refused = true }
                return completionHandler(.cancel)
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let over = lock.withLock {
                self.data.append(data)
                if self.data.count > TranscriptWebImageLoader.maximumBytes { refused = true }
                return refused
            }
            if over { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, TranscriptWebImageLoader.isAllowed(url) else {
                lock.withLock { refused = true }
                return completionHandler(nil)
            }
            var request = request
            request.setValue(nil, forHTTPHeaderField: "Referer")
            request.httpShouldHandleCookies = false
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            let reached = metrics.transactionMetrics.allSatisfy { transaction in
                guard transaction.resourceFetchType == .networkLoad, !transaction.isProxyConnection else { return true }
                return transaction.remoteAddress.map(TranscriptWebImageLoader.isPublic(address:)) ?? false
            }
            lock.withLock { reachedOnlyPublicAddresses = reached }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, result) = lock.withLock { () -> (CheckedContinuation<Data?, Never>?, Data?) in
                defer { self.continuation = nil }
                let ok = error == nil && !refused && reachedOnlyPublicAddresses && !data.isEmpty
                return (self.continuation, ok ? data : nil)
            }
            continuation?.resume(returning: result)
        }
    }
}
