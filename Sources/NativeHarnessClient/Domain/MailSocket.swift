import Foundation

enum MailSocketSecurity: String, Codable, Hashable, Sendable {
    case tls
    case startTLS
}

protocol MailSocket: AnyObject, Sendable {
    func read() async throws -> Data
    func write(_ data: Data) async throws
    func startTLS() async throws
    func close()
}

protocol MailSocketOpening: Sendable {
    func open(host: String, port: Int, tls: Bool) async throws -> any MailSocket
}

enum MailSocketFailure: Error, Equatable, LocalizedError {
    case unreachable(String)
    case closed
    case timedOut

    var errorDescription: String? {
        switch self {
        case let .unreachable(reason): reason
        case .closed: L10n.string("The connection to the server was lost.")
        case .timedOut: L10n.string("The server took too long to answer.")
        }
    }
}
