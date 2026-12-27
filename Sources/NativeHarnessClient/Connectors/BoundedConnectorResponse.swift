import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ConnectorResponseLimit: LocalizedError {
    let maximumBytes: Int

    var errorDescription: String? {
        L10n.format("The server's answer is larger than %@, the most Yardlet takes here.",
                    ByteCountFormatter.string(fromByteCount: Int64(maximumBytes), countStyle: .file))
    }
}

extension URLSessionConnectorTransport {
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        let (results, completion) = AsyncThrowingStream<(Data, HTTPURLResponse), Error>.makeStream()
        let receiver = BoundedConnectorResponse(maximumBytes: maximumBytes, completion: completion)
        let limited = URLSession(configuration: session.configuration, delegate: receiver, delegateQueue: nil)
        defer { limited.invalidateAndCancel() }
        limited.dataTask(with: request).resume()
        var iterator = results.makeAsyncIterator()
        let result = try await iterator.next()
        try Task.checkCancellation()
        guard let result else { throw URLError(.badServerResponse) }
        return result
    }
}

private final class BoundedConnectorResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let maximumBytes: Int
    let completion: AsyncThrowingStream<(Data, HTTPURLResponse), Error>.Continuation
    private var body = Data()

    init(maximumBytes: Int, completion: AsyncThrowingStream<(Data, HTTPURLResponse), Error>.Continuation) {
        self.maximumBytes = maximumBytes
        self.completion = completion
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard response.expectedContentLength <= Int64(maximumBytes) else {
            completion.finish(throwing: ConnectorResponseLimit(maximumBytes: maximumBytes))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= maximumBytes - body.count else {
            completion.finish(throwing: ConnectorResponseLimit(maximumBytes: maximumBytes))
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            completion.finish(throwing: ProxySignIn.named(error))
        } else if let response = task.response as? HTTPURLResponse {
            completion.yield((body, response))
            completion.finish()
        } else {
            completion.finish(throwing: URLError(.badServerResponse))
        }
    }
}
