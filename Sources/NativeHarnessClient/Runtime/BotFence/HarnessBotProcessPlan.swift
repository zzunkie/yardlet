import Foundation

struct HarnessBotProcessPlan: Equatable, Sendable {
    var arguments: [String] = []
    var environment: [String: String] = [:]
    var files: [String: String] = [:]
    var folders: [String] = []
    var locked: [String] = []
    var lockedInWorkspace: [String] = []
    var instructionsFile: String?
    var conversationFolder: String?
    var egress: [BotEgressRule] = []
    var reachesItselfOverLoopback = false
}

enum HarnessBotProcessPlans {
    static func plan(for kind: HarnessKind, policy: HarnessBotSessionPolicy, home: URL,
                     toolServer: String? = nil) -> HarnessBotProcessPlan? {
        guard policy.turnsOffConnectors, policy.blocksShellAndWeb else { return nil }
        switch kind {
        case .antigravityCLI:
            return antigravity(home: home, toolServer: toolServer, withoutTools: policy.withoutTools,
                               readsOnly: policy.readsOnly)
        case .grokBuild where policy.withoutTools:
            return grokToolFree(home: home)
        case .openCode where policy.withoutTools:
            return openCodeToolFree(home: home)
        case .kimiCode where policy.withoutTools:
            return kimiToolFree(home: home)
        case .kiroCLI where policy.withoutTools:
            return kiroToolFree(home: home)
        case .museCode where policy.withoutTools:
            return museToolFree(home: home)
        case .cursorAgent where policy.withoutTools:
            return cursorToolFree(home: home)
        case .pi where policy.withoutTools:
            return piToolFree(home: home)
        default: return nil
        }
    }

    static let sharedModelHosts = [
        "api.openai.com", "chatgpt.com", "auth.openai.com",
        "api.anthropic.com", "claude.ai", "console.anthropic.com",
        "generativelanguage.googleapis.com", "oauth2.googleapis.com", "www.googleapis.com",
        "api.x.ai", "accounts.x.ai",
        "openrouter.ai", "api.openrouter.ai",
        "api.groq.com", "api.mistral.ai", "api.deepseek.com",
        "api.moonshot.ai", "api.moonshot.cn",
        "*.amazonaws.com",
    ]

    static func grokToolFree(home: URL) -> HarnessBotProcessPlan {
        let config = """
        [permission]
        default = "deny"
        """
        return HarnessBotProcessPlan(
            arguments: ["--no-memory", "--disable-web-search", "--no-subagents", "--sandbox"],
            files: [".grok/config.toml": config],
            locked: [".grok/config.toml"],
            egress: ["api.x.ai", "x.ai", "accounts.x.ai", "console.x.ai", "*.x.ai"].map { BotEgressRule(host: $0) }
        )
    }

    static func openCodeToolFree(home: URL) -> HarnessBotProcessPlan {
        let config = text(.object([
            "permission": .object([
                "bash": .string("deny"),
                "edit": .string("deny"),
                "write": .string("deny"),
                "webfetch": .string("deny"),
                "websearch": .string("deny"),
                "task": .string("deny"),
                "mcp": .string("deny"),
            ]),
            "mcp": .object([:]),
        ]))
        return HarnessBotProcessPlan(
            environment: ["OPENCODE_CONFIG": home.appending(path: "opencode.json").path(percentEncoded: false)],
            files: ["opencode.json": config],
            locked: ["opencode.json"],
            egress: (sharedModelHosts + ["opencode.ai", "*.opencode.ai"]).map { BotEgressRule(host: $0) }
        )
    }

    static func kimiToolFree(home: URL) -> HarnessBotProcessPlan {
        HarnessBotProcessPlan(
            egress: ["api.moonshot.ai", "api.moonshot.cn", "kimi.com", "api.kimi.com", "auth.kimi.com", "*.kimi.com"]
                .map { BotEgressRule(host: $0) }
        )
    }

    static func kiroToolFree(home: URL) -> HarnessBotProcessPlan {
        HarnessBotProcessPlan(
            egress: ["*.amazonaws.com", "aws.amazon.com", "kiro.dev", "*.kiro.dev"].map { BotEgressRule(host: $0) }
        )
    }

    static func museToolFree(home: URL) -> HarnessBotProcessPlan {
        HarnessBotProcessPlan(
            arguments: ["--sandbox-network", "restricted"],
            egress: (sharedModelHosts + ["*.meta.com", "*.facebook.com"]).map { BotEgressRule(host: $0) }
        )
    }

    static func cursorToolFree(home: URL) -> HarnessBotProcessPlan {
        HarnessBotProcessPlan(
            arguments: ["--sandbox", "enabled"],
            egress: ["*.cursor.sh", "*.cursor.com", "api2.cursor.sh", "api3.cursor.sh", "api4.cursor.sh"]
                .map { BotEgressRule(host: $0) }
        )
    }

    static func piToolFree(home: URL) -> HarnessBotProcessPlan {
        HarnessBotProcessPlan(
            arguments: ["--no-builtin-tools", "--no-extensions", "--no-skills", "--no-session"],
            egress: sharedModelHosts.map { BotEgressRule(host: $0) }
        )
    }

    static func needsFence(_ kind: HarnessKind) -> Bool {
        let policy = HarnessBotSessionPolicy(turnsOffMemory: false, turnsOffConnectors: true, blocksShellAndWeb: true)
        return plan(for: kind, policy: policy, home: URL(filePath: "/")) != nil
    }

    static let antigravityDeniedPermissions = [
        "command(*)", "unsandboxed(*)", "read_url(*)", "execute_url(*)", "download_url(*)"
    ]

    static let antigravityFileTools = ["read_file", "write_file", "edit_file"]

    static let antigravityReadingTools = ["read_file"]

    static let antigravityHosts = [
        "daily-cloudcode-pa.googleapis.com", "cloudcode-pa.googleapis.com", "aicode.googleapis.com",
        "www.googleapis.com", "oauth2.googleapis.com"
    ]

    static func antigravity(home: URL, toolServer: String?, withoutTools: Bool,
                            readsOnly: Bool = false) -> HarnessBotProcessPlan {
        let allowed = withoutTools ? [] : (toolServer.map { ["mcp(\($0)/*)"] } ?? [])
        let settings = JSONValue.object(["permissions": .object([
            "allow": .array(allowed.map { .string($0) }),
            "deny": .array(antigravityDeniedPermissions.map { .string($0) })
        ])])
        let matcher = withoutTools ? "*"
            : deniedToolPattern(allowing: readsOnly ? antigravityReadingTools : antigravityFileTools,
                                prefixes: toolServer.map { ["mcp_\($0)_"] } ?? [])
        let deny = "printf '{\"decision\":\"deny\",\"reason\":\"Not available to this bot.\"}'"
        let hooks = JSONValue.object(["yardlet-bot": .object(["PreToolUse": .array([.object([
            "matcher": .string(matcher),
            "hooks": .array([.object(["type": .string("command"), "command": .string(deny), "timeout": .integer(10)])])
        ])])])])
        let noServers = text(.object(["mcpServers": .object([:])]))
        return HarnessBotProcessPlan(
            arguments: ["--gemini-dir", home.path(percentEncoded: false), "--disable-telemetry"],
            environment: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"],
            files: ["antigravity-cli/settings.json": text(settings), "config/hooks.json": text(hooks),
                    "config/mcp_config.json": noServers, "antigravity-cli/mcp_config.json": noServers,
                    "settings.json": "{}"],
            folders: ["config/plugins", "config/skills", "config/sidecars", "antigravity-cli/plugins",
                      "antigravity-cli/skills"],
            locked: ["antigravity-cli/settings.json", "config/hooks.json", "config/mcp_config.json",
                     "antigravity-cli/mcp_config.json", "settings.json", "GEMINI.md", "config/plugins", "config/skills",
                     "config/sidecars", "antigravity-cli/plugins", "antigravity-cli/skills"],
            lockedInWorkspace: readsOnly ? [] : [".agents", "_agents", ".gemini"],
            instructionsFile: "GEMINI.md",
            conversationFolder: "antigravity-cli",
            egress: antigravityHosts.map { BotEgressRule(host: $0) },
            reachesItselfOverLoopback: true)
    }

    static func deniedToolPattern(allowing names: [String], prefixes: [String]) -> String {
        "^" + (deniedBranch(names: Set(names), prefixes: Set(prefixes), at: "") ?? "") + "$"
    }

    private static func deniedBranch(names: Set<String>, prefixes: Set<String>, at path: String) -> String? {
        if prefixes.contains(path) { return nil }
        let longer = names.union(prefixes).filter { $0.count > path.count && $0.hasPrefix(path) }
        let next = Set(longer.map { $0[$0.index($0.startIndex, offsetBy: path.count)] }).sorted()
        var branches: [String] = names.contains(path) ? [] : [""]
        branches.append(next.isEmpty ? ".+" : "[^" + next.map { escaped($0) }.joined() + "].*")
        for character in next {
            if let child = deniedBranch(names: names, prefixes: prefixes, at: path + String(character)) {
                branches.append(escaped(character) + child)
            }
        }
        return "(?:" + branches.joined(separator: "|") + ")"
    }

    private static func escaped(_ character: Character) -> String {
        "\\^$.|?*+()[]{}-".contains(character) ? "\\" + String(character) : String(character)
    }

    static func text(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
