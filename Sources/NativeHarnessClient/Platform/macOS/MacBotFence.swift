import Darwin
import Foundation

enum BotProcessFences {
    static var current: any BotProcessFencing { MacBotFence() }
}

struct MacBotFence: BotProcessFencing {
    static let launcher = "/usr/bin/sandbox-exec"
    static let blockedServices = [
        "com.apple.coreservices.launchservicesd", "com.apple.nsurlsessiond", "com.apple.dnssd.service",
        "com.apple.coreservices.appleevents", "com.apple.cfnetwork.cfnetworkagent"
    ]

    var availability: BotFenceAvailability {
        FileManager.default.isExecutableFile(atPath: Self.launcher) ? .available
            : .unsupported("This macOS has no sandbox-exec, so Yardlet cannot fence this bot's agent.")
    }

    func fence(_ request: BotFenceRequest) throws -> BotFencedLaunch {
        guard availability == .available else { throw BotFenceError.unavailable(availability) }
        guard (1...65_535).contains(request.proxyPort) else { throw BotFenceError.unsafePath("port \(request.proxyPort)") }
        let raw = [request.executable] + request.writable.map(\.path) + request.writableFolders + request.reachableSockets
            + request.locked + request.deniedReadFolders + request.allowedReadFolders
        if let unsafe = raw.first(where: { !BotFenceEnvironment.isSafe($0) }) { throw BotFenceError.unsafePath(unsafe) }
        func checked(_ path: String) throws -> String {
            let resolved = Self.canonical(path)
            guard BotFenceEnvironment.isSafe(resolved) else { throw BotFenceError.unsafePath(resolved) }
            return resolved
        }
        var parameters: [String: String] = [:]
        var folders: [String] = []
        for (index, path) in request.writableFolders.enumerated() {
            parameters["FOLDER_\(index)"] = try checked(path)
            folders.append("(subpath (param \"FOLDER_\(index)\"))")
        }
        var prefixes: [String] = []
        for entry in request.writable {
            guard case let .namesStartingWith(path) = entry else { continue }
            prefixes.append("(regex #\"^\(Self.regexEscaped(try checked(path)))\")")
        }
        var sockets: [String] = []
        for (index, path) in request.reachableSockets.enumerated() {
            parameters["SOCKET_\(index)"] = try checked(path)
            sockets.append("(allow network-outbound (remote unix-socket (path-literal (param \"SOCKET_\(index)\"))))")
        }
        var locked: [String] = []
        for (index, path) in request.locked.enumerated() {
            parameters["LOCKED_\(index)"] = try checked(path)
            locked.append("(subpath (param \"LOCKED_\(index)\"))")
        }
        var deniedRead: [String] = []
        for (index, path) in request.deniedReadFolders.enumerated() {
            parameters["DENY_READ_\(index)"] = try checked(path)
            deniedRead.append("(subpath (param \"DENY_READ_\(index)\"))")
        }
        var allowedRead: [String] = []
        for (index, path) in request.allowedReadFolders.enumerated() {
            parameters["ALLOW_READ_\(index)"] = try checked(path)
            allowedRead.append("(subpath (param \"ALLOW_READ_\(index)\"))")
        }
        let profile = Self.profile(port: request.proxyPort, writable: folders + prefixes, sockets: sockets, locked: locked,
                                   loopback: request.reachesItselfOverLoopback, deniedRead: deniedRead, allowedRead: allowedRead)
        let defines = parameters.sorted { $0.key < $1.key }.flatMap { ["-D", "\($0.key)=\($0.value)"] }
        return BotFencedLaunch(executable: Self.launcher,
                               arguments: ["-p", profile] + defines + [request.executable] + request.arguments,
                               environment: BotFenceEnvironment.fenced(request.environment, port: request.proxyPort,
                                                                       temporary: request.temporary))
    }

    static let loopback = """
        (allow network-bind (local ip "localhost:*"))
        (allow network-inbound (local ip "localhost:*"))
        (allow network-outbound (remote ip "localhost:*"))
        """

    static func profile(port: Int, writable: [String], sockets: [String], locked: [String] = [],
                        loopback: Bool = false, deniedRead: [String] = [], allowedRead: [String] = []) -> String {
        let services = blockedServices.map { "(global-name \"\($0)\")" }.joined(separator: " ")
        let lockedRule = locked.isEmpty ? "" : "(deny file-write*\n    " + locked.joined(separator: "\n    ") + ")"
        let denyReadRule = deniedRead.isEmpty ? "" : "(deny file-read-data\n    " + deniedRead.joined(separator: "\n    ") + ")"
        let allowReadRule = deniedRead.isEmpty || allowedRead.isEmpty
            ? ""
            : "(allow file-read-data\n    " + allowedRead.joined(separator: "\n    ") + ")"
        return """
        (version 1)
        (allow default)
        (deny network*)
        (allow network-outbound (remote tcp "localhost:\(port)"))
        \(loopback ? Self.loopback : "")
        \(sockets.joined(separator: "\n"))
        (deny mach-lookup \(services))
        (deny appleevent-send)
        \(denyReadRule)
        \(allowReadRule)
        (deny file-write*)
        (allow file-write*
            \(writable.joined(separator: "\n    "))
            (literal "/dev/null")
            (literal "/dev/zero")
            (literal "/dev/dtracehelper")
            (regex #"^/dev/tty")
            (regex #"^/dev/fd/"))
        \(lockedRule)
        """
    }

    static func canonical(_ path: String) -> String {
        var missing: [String] = []
        var existing = path
        while true {
            if let resolved = realpath(existing, nil) {
                defer { free(resolved) }
                let base = String(cString: resolved)
                return missing.reversed().reduce(base) { $0 == "/" ? "/" + $1 : $0 + "/" + $1 }
            }
            let parent = (existing as NSString).deletingLastPathComponent
            guard errno == ENOENT, parent != existing, !parent.isEmpty else { return path }
            missing.append((existing as NSString).lastPathComponent)
            existing = parent
        }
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
