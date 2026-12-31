import Darwin
import Foundation

struct MacBotFence: BotProcessFencing {
    static let launcher = "/usr/bin/sandbox-exec"
    static let blockedServices = ["com.apple.coreservices.launchservicesd", "com.apple.nsurlsessiond"]

    var availability: BotFenceAvailability {
        FileManager.default.isExecutableFile(atPath: Self.launcher) ? .available
            : .unsupported("This macOS has no sandbox-exec, so Yardlet cannot fence this bot's agent.")
    }

    func fence(_ request: BotFenceRequest) throws -> BotFencedLaunch {
        guard availability == .available else { throw BotFenceError.unavailable(availability) }
        let paths = [request.executable] + request.writable.map(\.path) + request.writableFolders + request.reachableSockets
        if let unsafe = paths.first(where: { !BotFenceEnvironment.isSafe($0) }) { throw BotFenceError.unsafePath(unsafe) }
        guard (1...65_535).contains(request.proxyPort) else { throw BotFenceError.unsafePath("port \(request.proxyPort)") }
        var parameters: [String: String] = [:]
        var folders: [String] = []
        for (index, path) in request.writableFolders.enumerated() {
            parameters["FOLDER_\(index)"] = Self.canonical(path)
            folders.append("(subpath (param \"FOLDER_\(index)\"))")
        }
        var prefixes: [String] = []
        for entry in request.writable {
            guard case let .namesStartingWith(path) = entry else { continue }
            prefixes.append("(regex #\"^\(Self.regexEscaped(Self.canonical(path)))\")")
        }
        var sockets: [String] = []
        for (index, path) in request.reachableSockets.enumerated() {
            parameters["SOCKET_\(index)"] = Self.canonical(path)
            sockets.append("(allow network-outbound (remote unix-socket (path-literal (param \"SOCKET_\(index)\"))))")
        }
        let profile = Self.profile(port: request.proxyPort, writable: folders + prefixes, sockets: sockets)
        let defines = parameters.sorted { $0.key < $1.key }.flatMap { ["-D", "\($0.key)=\($0.value)"] }
        return BotFencedLaunch(executable: Self.launcher,
                               arguments: ["-p", profile] + defines + [request.executable] + request.arguments,
                               environment: BotFenceEnvironment.proxied(request.environment, port: request.proxyPort))
    }

    static func profile(port: Int, writable: [String], sockets: [String]) -> String {
        let services = blockedServices.map { "(global-name \"\($0)\")" }.joined(separator: " ")
        return """
        (version 1)
        (allow default)
        (deny network*)
        (allow network-outbound (remote ip "localhost:\(port)"))
        \(sockets.joined(separator: "\n"))
        (deny mach-lookup \(services))
        (deny file-write*)
        (allow file-write*
            \(writable.joined(separator: "\n    "))
            (literal "/dev/null")
            (literal "/dev/zero")
            (literal "/dev/dtracehelper")
            (regex #"^/dev/tty")
            (regex #"^/dev/fd/"))
        """
    }

    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func regexEscaped(_ path: String) -> String {
        var escaped = ""
        for character in path {
            if "\\^$.|?*+()[]{}".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }
}
