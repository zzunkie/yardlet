import Foundation

struct HarnessBotProcessPlan: Equatable, Sendable {
    var arguments: [String] = []
    var environment: [String: String] = [:]
    var files: [String: String] = [:]
    var locked: [String] = []
    var egress: [BotEgressRule] = []
    var reachesItselfOverLoopback = false
}

enum HarnessBotProcessPlans {
    static func plan(for kind: HarnessKind, policy: HarnessBotSessionPolicy, home: URL,
                     toolServer: String? = nil) -> HarnessBotProcessPlan? {
        guard policy.turnsOffConnectors, policy.blocksShellAndWeb else { return nil }
        switch kind {
        case .antigravityCLI: return antigravity(home: home, toolServer: toolServer)
        default: return nil
        }
    }

    static let antigravityDeniedPermissions = [
        "command(*)", "unsandboxed(*)", "read_url(*)", "execute_url(*)", "download_url(*)"
    ]

    static let antigravityDeniedTools = [
        "search_web", "run_command", "manage_task", "define_subagent", "invoke_subagent", "manage_subagents",
        "send_message", "schedule", "run_workflow", "swarm"
    ]

    static let antigravityHosts = [
        "daily-cloudcode-pa.googleapis.com", "cloudcode-pa.googleapis.com", "aicode.googleapis.com",
        "www.googleapis.com", "oauth2.googleapis.com"
    ]

    static func antigravity(home: URL, toolServer: String?) -> HarnessBotProcessPlan {
        let settings = JSONValue.object(["permissions": .object([
            "allow": .array(toolServer.map { [.string("mcp(\($0)/*)")] } ?? []),
            "deny": .array(antigravityDeniedPermissions.map { .string($0) })
        ])])
        let deny = "printf '{\"decision\":\"deny\",\"reason\":\"Not available to this bot.\"}'"
        let hooks = JSONValue.object(["yardlet-bot": .object(["PreToolUse": .array([.object([
            "matcher": .string("^(" + antigravityDeniedTools.joined(separator: "|") + ")$"),
            "hooks": .array([.object(["type": .string("command"), "command": .string(deny), "timeout": .integer(10)])])
        ])])])])
        let path = home.path(percentEncoded: false)
        return HarnessBotProcessPlan(
            arguments: ["--gemini-dir", path, "--disable-telemetry"],
            environment: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"],
            files: ["antigravity-cli/settings.json": text(settings),
                    "config/hooks.json": text(hooks)],
            locked: ["antigravity-cli/settings.json", "config/hooks.json", "antigravity-cli/plugins",
                     "antigravity-cli/skills"],
            egress: antigravityHosts.map { BotEgressRule(host: $0) },
            reachesItselfOverLoopback: true)
    }

    static func text(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
