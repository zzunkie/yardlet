import Foundation

protocol BotEgressProxying: AnyObject, Sendable {
    var port: Int { get }
    var socketPath: String? { get }
    func stop()
}

enum BotEgressProxyError: Error, Equatable, LocalizedError {
    case unsupported
    case listenFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported: "This computer cannot run Yardlet's bot proxy."
        case let .listenFailed(reason): "Yardlet could not start the bot proxy: \(reason)"
        }
    }
}
