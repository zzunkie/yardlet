import Foundation

struct BotBubblewrapFence: BotProcessFencing {
    static let bridgeName = "socat"
    static let fenceName = "bwrap"

    var find: @Sendable (String) -> String? = BotBubblewrapFence.onSearchPath

    var availability: BotFenceAvailability {
        let missing = [Self.fenceName, Self.bridgeName].filter { find($0) == nil }
        guard !missing.isEmpty else { return .available }
        return .missing(tools: missing, advice: "Install bubblewrap and socat (for example `sudo apt install bubblewrap "
            + "socat`) so Yardlet can keep this bot's agent inside its folder and away from the network.")
    }

    func fence(_ request: BotFenceRequest) throws -> BotFencedLaunch {
        guard let bwrap = find(Self.fenceName), let socat = find(Self.bridgeName) else {
            throw BotFenceError.unavailable(availability)
        }
        guard let socket = request.proxySocket else {
            throw BotFenceError.unavailable(.unsupported("The bot's proxy has no socket to carry into the fence."))
        }
        let paths = [request.executable, socket] + request.writable.map(\.path) + request.writableFolders
            + request.reachableSockets
        if let unsafe = paths.first(where: { !BotFenceEnvironment.isSafe($0) }) { throw BotFenceError.unsafePath(unsafe) }
        var arguments = ["--die-with-parent", "--new-session", "--unshare-net", "--unshare-ipc",
                         "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc"]
        for folder in request.writableFolders {
            arguments += ["--bind-try", folder, folder]
        }
        for entry in request.writable {
            guard case let .namesStartingWith(prefix) = entry else { continue }
            arguments += ["--bind-try", prefix, prefix]
        }
        for path in [socket] + request.reachableSockets {
            arguments += ["--bind", path, path]
        }
        let bridge = "\(socat) TCP-LISTEN:\(request.proxyPort),bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:\"$0\" & "
            + "exec \"$@\""
        arguments += ["--", "/bin/sh", "-c", bridge, socket, request.executable] + request.arguments
        return BotFencedLaunch(executable: bwrap, arguments: arguments,
                               environment: BotFenceEnvironment.proxied(request.environment, port: request.proxyPort))
    }

    static func onSearchPath(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        return path.split(separator: ":").map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
