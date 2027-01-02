import Foundation

struct HarnessBotProcessPlan: Equatable, Sendable {
    var leadingArguments: [String] = []
    var arguments: [String] = []
    var environment: [String: String] = [:]
    var files: [String: String] = [:]
    var workspaceFiles: [String: String] = [:]
    var folders: [String] = []
    var locked: [String] = []
    var lockedInWorkspace: [String] = []
    var readableInPersonalHome: [String] = []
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

    static func supportsToolFreeDrafting(_ kind: HarnessKind,
                                         fencing: any BotProcessFencing = BotProcessFences.current) -> Bool {
        switch kind {
        case .claudeCode, .codex:
            return true
        default:
            return fencing.availability == .available
                && plan(for: kind, policy: .toolFree, home: URL(filePath: "/")) != nil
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
        let overlay = text(.object([
            "cli": .object(["use_leader": .bool(false)]),
            "permission": .object(["default": .string("deny")]),
        ]))
        let socket = home.appending(path: "leader.sock").path(percentEncoded: false)
        return HarnessBotProcessPlan(
            leadingArguments: ["--no-memory", "--no-subagents", "--disable-web-search", "--deny", "*"],
            arguments: ["--leader-socket", socket],
            environment: [
                "GROK_MEMORY": "0",
                "GROK_SUBAGENTS": "0",
                "GROK_WEB_FETCH": "0",
                "GROK_SANDBOX": "read-only",
                "GROK_CONFIG": overlay,
                "GROK_LEADER_SOCKET": socket,
            ],
            workspaceFiles: [".grok/config.toml": config],
            lockedInWorkspace: [".grok/config.toml"],
            readableInPersonalHome: [".grok"],
            egress: ["api.x.ai", "x.ai", "accounts.x.ai", "console.x.ai", "*.x.ai"].map { BotEgressRule(host: $0) }
        )
    }

    static func openCodeToolFree(home: URL) -> HarnessBotProcessPlan {
        let config = text(.object([
            "permission": .object([
                "*": .string("deny"),
                "bash": .string("deny"),
                "edit": .string("deny"),
                "write": .string("deny"),
                "read": .string("deny"),
                "glob": .string("deny"),
                "grep": .string("deny"),
                "list": .string("deny"),
                "external_directory": .string("deny"),
                "webfetch": .string("deny"),
                "websearch": .string("deny"),
                "task": .string("deny"),
                "mcp": .string("deny"),
            ]),
            "mcp": .object([:]),
        ]))
        return HarnessBotProcessPlan(
            environment: [
                "OPENCODE_CONFIG": home.appending(path: "opencode.json").path(percentEncoded: false),
                "XDG_DATA_HOME": home.appending(path: "data", directoryHint: .isDirectory).path(percentEncoded: false),
                "XDG_STATE_HOME": home.appending(path: "state", directoryHint: .isDirectory).path(percentEncoded: false),
                "XDG_CACHE_HOME": home.appending(path: "cache", directoryHint: .isDirectory).path(percentEncoded: false),
            ],
            files: ["opencode.json": config],
            folders: ["data", "state", "cache"],
            locked: ["opencode.json"],
            readableInPersonalHome: [".local/share/opencode", ".config/opencode"],
            egress: (sharedModelHosts + ["opencode.ai", "*.opencode.ai"]).map { BotEgressRule(host: $0) }
        )
    }

    static func kiroToolFree(home: URL) -> HarnessBotProcessPlan {
        HarnessBotProcessPlan(
            arguments: ["--trust-tools="],
            readableInPersonalHome: [".kiro", ".aws/sso/cache"],
            egress: ["*.amazonaws.com", "aws.amazon.com", "kiro.dev", "*.kiro.dev"].map { BotEgressRule(host: $0) }
        )
    }

    static func museToolFree(home: URL) -> HarnessBotProcessPlan {
        HarnessBotProcessPlan(
            arguments: [
                "--no-session-log",
                "--disable-shell",
                "--disable-write",
                "--disable-request-user-input",
                "--sandbox-network", "restricted",
            ],
            readableInPersonalHome: [".muse", ".config/muse"],
            egress: (sharedModelHosts + ["*.meta.com", "*.facebook.com"]).map { BotEgressRule(host: $0) }
        )
    }

    static func cursorToolFree(home: URL) -> HarnessBotProcessPlan {
        let cursorDir = home.appending(path: "cursor", directoryHint: .isDirectory).path(percentEncoded: false)
        return HarnessBotProcessPlan(
            environment: [
                "CURSOR_CONFIG_DIR": cursorDir,
                "XDG_CONFIG_HOME": cursorDir,
                "XDG_DATA_HOME": home.appending(path: "data", directoryHint: .isDirectory).path(percentEncoded: false),
                "XDG_STATE_HOME": home.appending(path: "state", directoryHint: .isDirectory).path(percentEncoded: false),
                "XDG_CACHE_HOME": home.appending(path: "cache", directoryHint: .isDirectory).path(percentEncoded: false),
            ],
            folders: ["cursor", "data", "state", "cache"],
            readableInPersonalHome: [".local/share/cursor-agent", ".cursor/cli-config.json"],
            egress: ["*.cursor.sh", "*.cursor.com", "api2.cursor.sh", "api3.cursor.sh", "api4.cursor.sh"]
                .map { BotEgressRule(host: $0) }
        )
    }

    static func piToolFree(home: URL) -> HarnessBotProcessPlan {
        HarnessBotProcessPlan(
            arguments: ["--no-builtin-tools", "--no-extensions", "--no-skills", "--no-session"],
            readableInPersonalHome: [".pi", ".npm", ".nvm", ".volta", ".fnm", ".local"],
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
            readableInPersonalHome: [".gemini", ".config/antigravity-cli"],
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
