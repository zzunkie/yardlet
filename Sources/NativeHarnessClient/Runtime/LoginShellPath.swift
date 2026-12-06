import Foundation

enum LoginShellPath {
    static let timeout: Duration = .seconds(5)

    static let claudeSignInNames = ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"]

    struct Reading: Equatable, Sendable {
        var path: String?
        var claudeSignInVariables: [String] = []
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var reading: Task<Void, Never>?
        var path: String?
        var claudeSignInVariables: [String] = []
    }

    private static let state = State()

    static func startReading(shell: String, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard FileHandle(forUpdatingAtPath: "/dev/tty") == nil else { return }
        state.lock.withLock {
            guard state.reading == nil else { return }
            state.reading = Task.detached(priority: .userInitiated) {
                let found = await reading(shell: URL(filePath: shell), environment: environment)
                state.lock.withLock {
                    state.path = found.path
                    state.claudeSignInVariables = found.claudeSignInVariables
                }
            }
        }
    }

    static func ready() async {
        await state.lock.withLock { state.reading }?.value
    }

    static var value: String? {
        state.lock.withLock { state.path }
    }

    static var claudeSignInVariables: [String] {
        state.lock.withLock { state.claudeSignInVariables }
    }

    static func read(shell: URL, environment: [String: String], timeout: Duration = timeout) async -> String? {
        await reading(shell: shell, environment: environment, timeout: timeout).path
    }

    static func reading(shell: URL, environment: [String: String], timeout: Duration = timeout) async -> Reading {
        let file = FileManager.default.temporaryDirectory.appending(path: "Yardlet-login-path-\(UUID().uuidString)")
        let names = file.appendingPathExtension("names")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: names)
        }
        let process = Process()
        process.executableURL = shell
        let list = claudeSignInNames.joined(separator: " ")
        process.arguments = ["-l", "-i", "-c", #"/usr/bin/printenv PATH > "$YARDLET_LOGIN_PATH_FILE"; "#
            + #"/bin/sh -c 'for v in \#(list); do [ -n "$(/usr/bin/printenv "$v")" ] && echo "$v"; done' > "$YARDLET_LOGIN_NAMES_FILE""#]
        process.environment = environment.merging([
            "YARDLET_LOGIN_PATH_FILE": file.path(percentEncoded: false),
            "YARDLET_LOGIN_NAMES_FILE": names.path(percentEncoded: false),
            "DISABLE_AUTO_UPDATE": "true",
            "ZSH_DISABLE_COMPFIX": "true"
        ]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exit: ProcessExit
        do { exit = try ProcessExit(running: process) } catch { return Reading() }
        guard await exit.wait(timeout: timeout) else {
            NativeProcessTree.terminate(process: process)
            return Reading()
        }
        let path = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let set = ((try? String(contentsOf: names, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init)
        return Reading(path: path?.isEmpty == false ? path : nil,
                       claudeSignInVariables: claudeSignInNames.filter(set.contains))
    }
}
