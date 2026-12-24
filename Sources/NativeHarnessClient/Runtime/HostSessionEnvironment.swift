import Foundation
#if os(Windows)
import WinSDK
#endif

enum HostSessionEnvironment {
    private static let names: Set<String> = [
        "CLAUDECODE", "CLAUDE_PID", "CLAUDE_CONFIG_DIR", "CLAUDE_EFFORT", "ENABLE_CLAUDEAI_MCP_SERVERS",
        "DISABLE_AUTOUPDATER", "DISABLE_MICROCOMPACT", "MCP_CONNECTION_NONBLOCKING", "MCP_SERVER_CONNECTION_BATCH_SIZE",
        "USE_STAGING_OAUTH", "USE_LOCAL_OAUTH", "AI_AGENT", "API_TIMEOUT_MS",
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_CUSTOM_HEADERS"
    ]
    private static let prefixes = ["CLAUDE_CODE_", "CLAUDE_AGENT_SDK_", "CLAUDE_PREVIEW_"]
    private static let gitBashPath = "CLAUDE_CODE_GIT_BASH_PATH"
    private static let remoteShellNames: Set<String> = ["SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY"]

    static func hostVariables(in environment: [String: String]) -> [String] {
        let inClaudeSession = environment["CLAUDECODE"] != nil || environment["CLAUDE_CODE_ENTRYPOINT"] != nil
        return environment.keys.filter { key in
            remoteShellNames.contains(key)
                || inClaudeSession && key != gitBashPath && (names.contains(key) || prefixes.contains { key.hasPrefix($0) })
        }.sorted()
    }

    @discardableResult
    static func detachFromHostSession(keeping kept: Set<String> = []) -> Int {
        let left = hostVariables(in: ProcessInfo.processInfo.environment).filter { !kept.contains($0) }
        left.forEach(forget)
        return left.count
    }

    static func forget(_ name: String) {
#if os(Windows)
        _ = _putenv_s(name, "")
        _ = name.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW($0, nil) }
#else
        unsetenv(name)
#endif
    }
}
