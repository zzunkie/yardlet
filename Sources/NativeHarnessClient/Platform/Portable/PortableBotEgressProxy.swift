import Foundation

enum BotEgressProxies {
    static func start(_ policy: BotEgressPolicy, socketPath: String? = nil) throws -> any BotEgressProxying {
        throw BotEgressProxyError.unsupported
    }
}
