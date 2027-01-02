import Foundation

enum BotFenceWritable: Equatable, Hashable, Sendable {
    case folder(String)
    case namesStartingWith(String)

    var path: String {
        switch self {
        case let .folder(path), let .namesStartingWith(path): path
        }
    }
}

struct BotFenceRequest: Equatable, Sendable {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var workspace: String
    var temporary: String
    var writable: [BotFenceWritable] = []
    var proxyPort: Int
    var proxySocket: String?
    var reachableSockets: [String] = []
    var locked: [String] = []
    var deniedReadFolders: [String] = []
    var allowedReadFolders: [String] = []
    var reachesItselfOverLoopback = false
    var writesWorkspace = true

    var writableFolders: [String] {
        (writesWorkspace ? [workspace, temporary] : [temporary])
            + writable.compactMap { if case let .folder(path) = $0 { path } else { nil } }
    }
}

struct BotFencedLaunch: Equatable, Sendable {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
}

enum BotFenceAvailability: Equatable, Sendable {
    case available
    case missing(tools: [String], advice: String)
    case unsupported(String)
}

enum BotFenceError: Error, Equatable, LocalizedError {
    case unavailable(BotFenceAvailability)
    case unsafePath(String)

    var errorDescription: String? {
        switch self {
        case let .unavailable(.missing(_, advice)): advice
        case let .unavailable(.unsupported(reason)): reason
        case .unavailable(.available): nil
        case let .unsafePath(path): "Yardlet cannot fence a bot with this path: \(path)"
        }
    }
}

protocol BotProcessFencing: Sendable {
    var availability: BotFenceAvailability { get }
    var needsProxySocket: Bool { get }
    func fence(_ request: BotFenceRequest) throws -> BotFencedLaunch
}

extension BotProcessFencing {
    var needsProxySocket: Bool { false }
}

enum BotFenceEnvironment {
    static let proxyNames = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"]

    static let temporaryNames = ["TMPDIR", "TMP", "TEMP"]

    static func fenced(_ environment: [String: String], port: Int, temporary: String) -> [String: String] {
        var environment = proxied(environment, port: port)
        environment["TMPDIR"] = temporary
        for name in temporaryNames.dropFirst() where environment[name] != nil { environment[name] = temporary }
        return environment
    }

    static func proxied(_ environment: [String: String], port: Int) -> [String: String] {
        var environment = environment
        let address = "http://127.0.0.1:\(port)"
        for name in proxyNames {
            environment[name] = address
            environment[name.lowercased()] = address
        }
        environment["NO_PROXY"] = ""
        environment["no_proxy"] = ""
        return environment
    }

    static func isSafe(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains(where: { $0 == "\"" || $0.isNewline || $0 == "\0" })
            && !path.split(separator: "/").contains("..")
    }
}

struct BotFenceWithoutAdmin: BotProcessFencing {
    var availability: BotFenceAvailability {
        .unsupported("This computer offers no process fence that works without administrator rights, so Yardlet "
            + "relies on the agent's own settings to keep this bot in.")
    }

    func fence(_ request: BotFenceRequest) throws -> BotFencedLaunch {
        throw BotFenceError.unavailable(availability)
    }
}
