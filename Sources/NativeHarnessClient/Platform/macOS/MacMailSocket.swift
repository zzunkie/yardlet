import Foundation

struct LiveMailSockets: MailSocketOpening {
    static let isSupported = true

    func open(host: String, port: Int, tls: Bool) async throws -> any MailSocket {
        let socket = StreamMailSocket(host: host, port: port)
        if tls { try await socket.startTLS() }
        return socket
    }
}

final class StreamMailSocket: MailSocket, @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionStreamTask
    private let calls = MailStreamCalls()
    static let readTimeout: TimeInterval = 120

    init(host: String, port: Int) {
        session = URLSession(configuration: .ephemeral)
        task = session.streamTask(withHostName: host, port: port)
        task.resume()
    }

    func read() async throws -> Data {
        let task = task
        return try await calls.perform(onCancel: close) { finish in
            task.readData(ofMinLength: 1, maxLength: 65_536, timeout: Self.readTimeout) { data, _, error in
                finish(error.map { .failure(Self.failure($0)) } ?? .success(data ?? Data()))
            }
        }
    }

    func write(_ data: Data) async throws {
        let task = task
        try await calls.perform(onCancel: close) { (finish: @escaping @Sendable (Result<Void, Error>) -> Void) in
            task.write(data, timeout: 60) { error in
                finish(error.map { .failure(Self.failure($0)) } ?? .success(()))
            }
        }
    }

    func startTLS() async throws {
        task.startSecureConnection()
    }

    func close() {
        calls.close()
        task.cancel()
        session.invalidateAndCancel()
    }

    private static func failure(_ error: Error) -> Error {
        let code = (error as? URLError)?.code
        return switch code {
        case .timedOut?: MailSocketFailure.timedOut
        case .networkConnectionLost?, .cancelled?: MailSocketFailure.closed
        default: MailSocketFailure.unreachable(error.localizedDescription)
        }
    }
}
