import Foundation

struct HarnessBotCapabilities: Codable, Hashable, Sendable {
    var separateInstructions: Bool
    var detectsCompaction: Bool
    var turnsOffMemoryPerSession: Bool
    var turnsOffConnectors: Bool
    var blocksShellAndWebExfiltration: Bool

    static let none = HarnessBotCapabilities(separateInstructions: false, detectsCompaction: false,
                                             turnsOffMemoryPerSession: false, turnsOffConnectors: false,
                                             blocksShellAndWebExfiltration: false)

    var canReadMailAndCalendar: Bool { turnsOffConnectors && blocksShellAndWebExfiltration }
}

struct HarnessBotSessionPolicy: Equatable, Hashable, Sendable {
    var turnsOffMemory: Bool
    var turnsOffConnectors: Bool
    var blocksShellAndWeb: Bool

    static let unrestricted = HarnessBotSessionPolicy(turnsOffMemory: false, turnsOffConnectors: false,
                                                      blocksShellAndWeb: false)
}

protocol HarnessBotSessionConfiguring: Actor {
    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) async -> Bool
}

enum HarnessBotLaunch {
    static let blockedClaudeTools = ["Bash", "WebFetch", "WebSearch"]

    static func claudeArguments(_ policy: HarnessBotSessionPolicy?) -> [String] {
        guard let policy else { return [] }
        var arguments: [String] = []
        if policy.turnsOffConnectors { arguments.append("--strict-mcp-config") }
        if policy.blocksShellAndWeb { arguments += ["--disallowedTools"] + blockedClaudeTools }
        return arguments
    }

    static func claudeEnvironment(_ policy: HarnessBotSessionPolicy?, into environment: inout [String: String]) {
        guard let policy else { return }
        if policy.turnsOffMemory { ExecutableLookup.current.set("CLAUDE_CODE_DISABLE_AUTO_MEMORY", to: "1", in: &environment) }
        if policy.turnsOffConnectors {
            ExecutableLookup.current.set(ClaudeAIConnectorPreference.environmentVariable, to: "false", in: &environment)
        }
    }

    static func codexConfig(_ policy: HarnessBotSessionPolicy?, mcpServers: [String], into config: inout [String: JSONValue]) {
        guard let policy else { return }
        if policy.turnsOffMemory { config["features.memories"] = .bool(false) }
        if policy.turnsOffConnectors {
            config["features.apps"] = .bool(false)
            for name in mcpServers where !name.contains(".") { config["mcp_servers.\(name).enabled"] = .bool(false) }
        }
        if policy.blocksShellAndWeb {
            config["web_search"] = .string("disabled")
            config["sandbox_workspace_write.network_access"] = .bool(false)
        }
    }
}
