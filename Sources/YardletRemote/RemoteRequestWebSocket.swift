#if os(Windows)
import Foundation
import FoundationNetworking

public final class RemoteRequestWebSocket: Sendable {
    public typealias Message = URLSessionWebSocketTask.Message
    public typealias CloseCode = URLSessionWebSocketTask.CloseCode

    private let socket: RemoteClientWebSocket

    public init(_ request: URLRequest, protocols: [String] = [], maximumMessageSize: Int) {
        var headers = request.allHTTPHeaderFields ?? [:]
        if !protocols.isEmpty { headers["Sec-WebSocket-Protocol"] = protocols.joined(separator: ", ") }
        socket = RemoteClientWebSocket.connecting(to: request.url ?? URL(filePath: "/"), headers: headers,
                                                  maximumMessageSize: maximumMessageSize, timeout: request.timeoutInterval)
    }

    public var selectedProtocol: String? { socket.selectedProtocol }

    public func resume() { socket.resume() }
    public func send(_ message: Message) async throws { try await socket.send(message) }
    public func receive() async throws -> Message { try await socket.receive() }
    public func cancel(with code: CloseCode, reason: Data?) { socket.cancel(with: code, reason: reason) }
}
#endif
