import Foundation

struct HarnessBotCapabilities: Codable, Hashable, Sendable {
    var separateInstructions: Bool
    var detectsCompaction: Bool
    var turnsOffMemoryPerSession: Bool
    var turnsOffConnectors: Bool
    var blocksShellAndWebExfiltration: Bool
    var unattendedRunsConfirmed = false
    var drawsImages = false
    var keepsWorkspaceReadOnly = false

    static let none = HarnessBotCapabilities(separateInstructions: false, detectsCompaction: false,
                                             turnsOffMemoryPerSession: false, turnsOffConnectors: false,
                                             blocksShellAndWebExfiltration: false)

    var closesEveryWayOut: Bool { turnsOffConnectors && blocksShellAndWebExfiltration }

    var canReadMailAndCalendar: Bool { closesEveryWayOut }
}

struct HarnessBotSessionPolicy: Equatable, Hashable, Sendable {
    var turnsOffMemory: Bool
    var turnsOffConnectors: Bool
    var blocksShellAndWeb: Bool
    var withoutTools = false
    var readsOnly = false
    var home: URL?

    var restricts: Bool { turnsOffMemory || turnsOffConnectors || blocksShellAndWeb || withoutTools || readsOnly }

    static let unrestricted = HarnessBotSessionPolicy(turnsOffMemory: false, turnsOffConnectors: false,
                                                      blocksShellAndWeb: false)
    static let toolFree = HarnessBotSessionPolicy(turnsOffMemory: true, turnsOffConnectors: true, blocksShellAndWeb: true,
                                                  withoutTools: true)

    static func readOnly(_ capabilities: HarnessBotCapabilities) -> HarnessBotSessionPolicy {
        HarnessBotSessionPolicy(turnsOffMemory: capabilities.turnsOffMemoryPerSession, turnsOffConnectors: true,
                                blocksShellAndWeb: true, readsOnly: capabilities.keepsWorkspaceReadOnly)
    }
}

struct HarnessGlobalInstructions: Codable, Hashable, Sendable {
    var configFolder: String
    var files: [String]
}

protocol HarnessBotSessionConfiguring: Actor {
    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) async -> Bool
}

enum HarnessBotLaunch {
    static let blockedClaudeTools = [
        "Bash", "PowerShell", "Monitor", "WebFetch", "WebSearch", "RemoteTrigger", "Agent", "Task", "Workflow"
    ]
    static let claudeEditingTools = ["Edit", "MultiEdit", "Write", "NotebookEdit"]
    static let codexReadingShellFeatures: Set<String> = ["shell_tool", "unified_exec"]
    static let codexConnectorFeatures = ["apps", "plugins", "remote_plugin", "tool_suggest", "skill_mcp_dependency_install"]
    static let codexShellAndWebFeatures = [
        "shell_tool", "unified_exec", "code_mode_host", "browser_use", "browser_use_external",
        "browser_use_full_cdp_access", "computer_use", "in_app_browser", "hooks", "multi_agent", "multi_agent_v2",
        "code_mode", "code_mode_only", "config_tools", "image_generation", "view_image"
    ]

    static func claudeArguments(_ policy: HarnessBotSessionPolicy?) -> [String] {
        guard let policy else { return [] }
        var arguments: [String] = []
        if policy.turnsOffConnectors { arguments.append("--strict-mcp-config") }
        if policy.blocksShellAndWeb {
            arguments += ["--restricted", "--no-chrome", "--disallowedTools"] + blockedClaudeTools
                + (policy.readsOnly ? claudeEditingTools : [])
        }
        if policy.withoutTools { arguments += ["--tools", ""] }
        return arguments
    }

    static func claudeEnvironment(_ policy: HarnessBotSessionPolicy?, into environment: inout [String: String]) {
        guard let policy else { return }
        if policy.turnsOffMemory { ExecutableLookup.current.set("CLAUDE_CODE_DISABLE_AUTO_MEMORY", to: "1", in: &environment) }
        if policy.turnsOffConnectors {
            ExecutableLookup.current.set(ClaudeAIConnectorPreference.environmentVariable, to: "false", in: &environment)
            ExecutableLookup.current.set("CLAUDE_CODE_DISABLE_ARTIFACT", to: "1", in: &environment)
        }
    }

    static func codexConfig(_ policy: HarnessBotSessionPolicy?, mcpServers: [String], into config: inout [String: JSONValue]) {
        guard let policy else { return }
        if policy.turnsOffMemory { config["features.memories"] = .bool(false) }
        if policy.turnsOffConnectors {
            for feature in codexConnectorFeatures { config["features.\(feature)"] = .bool(false) }
            var servers = config["mcp_servers"]?.objectValue ?? [:]
            for name in mcpServers where servers[name] == nil { servers[name] = .object(["enabled": .bool(false)]) }
            if !servers.isEmpty { config["mcp_servers"] = .object(servers) }
        }
        if policy.blocksShellAndWeb {
            for feature in codexShellAndWebFeatures where !(policy.readsOnly && codexReadingShellFeatures.contains(feature)) {
                config["features.\(feature)"] = .bool(false)
            }
            config["agents.enabled"] = .bool(false)
            config["web_search"] = .string("disabled")
            config["sandbox_workspace_write.network_access"] = .bool(false)
        }
    }
}
