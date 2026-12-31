import Foundation

struct HarnessKind: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var id: String { rawValue }

    static let codex = HarnessKind(rawValue: "codex")
    static let claudeCode = HarnessKind(rawValue: "claude-code")
    static let museCode = HarnessKind(rawValue: "muse-code")
    static let openCode = HarnessKind(rawValue: "opencode")
    static let cursorAgent = HarnessKind(rawValue: "cursor-agent")
    static let antigravityCLI = HarnessKind(rawValue: "antigravity-cli")
    static let kimiCode = HarnessKind(rawValue: "kimi-code")
    static let grokBuild = HarnessKind(rawValue: "grok-build")
    static let hermes = HarnessKind(rawValue: "hermes-agent")
    static let kiroCLI = HarnessKind(rawValue: "kiro-cli")
    static let pi = HarnessKind(rawValue: "pi")

    var displayName: String {
        HarnessCatalog.descriptor(for: self)?.displayName ?? rawValue
    }

    var shortDisplayName: String {
        HarnessCatalog.descriptor(for: self)?.shortName ?? displayName
    }

    var symbolName: String {
        HarnessCatalog.descriptor(for: self)?.symbolName ?? "puzzlepiece.extension"
    }
}

enum HarnessTransportKind: String, Codable, Hashable, Sendable {
    case codexAppServer
    case claudeStreamJSON
    case msp
    case acp
    case piRPC
    case cursorStreamJSON
}

enum HarnessRole: String, Codable, Hashable, Sendable {
    case coding, personalAgent
}

struct HarnessDescriptor: Identifiable, Codable, Hashable, Sendable {
    let id: HarnessKind
    let displayName: String
    let shortName: String
    let symbolName: String
    let transport: HarnessTransportKind
    let executableName: String
    let launchArguments: [String]
    let relativeExecutablePaths: [String]
    let websiteURL: URL
    let repositoryURL: URL?
    let isLegacy: Bool
    let role: HarnessRole
    let vendor: String
    let bot: HarnessBotCapabilities
    let globalInstructions: HarnessGlobalInstructions?

    var isPrimaryCodingHarness: Bool { role == .coding }

    init(
        id: HarnessKind,
        displayName: String,
        shortName: String,
        symbolName: String,
        transport: HarnessTransportKind,
        executableName: String,
        launchArguments: [String],
        relativeExecutablePaths: [String],
        websiteURL: URL,
        repositoryURL: URL? = nil,
        isLegacy: Bool = false,
        role: HarnessRole = .coding,
        vendor: String,
        bot: HarnessBotCapabilities = .none,
        globalInstructions: HarnessGlobalInstructions? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.shortName = shortName
        self.symbolName = symbolName
        self.transport = transport
        self.executableName = executableName
        self.launchArguments = launchArguments
        self.relativeExecutablePaths = relativeExecutablePaths
        self.websiteURL = websiteURL
        self.repositoryURL = repositoryURL
        self.isLegacy = isLegacy
        self.role = role
        self.vendor = vendor
        self.bot = bot
        self.globalInstructions = globalInstructions
    }
}

enum HarnessCatalog {
    static let builtIns: [HarnessDescriptor] = [
        HarnessDescriptor(
            id: .codex,
            displayName: "Codex",
            shortName: "Codex",
            symbolName: "terminal",
            transport: .codexAppServer,
            executableName: "codex",
            launchArguments: ["app-server", "--stdio"],
            relativeExecutablePaths: [".local/bin/codex"],
            websiteURL: URL(string: "https://openai.com/codex/")!,
            vendor: "openai",
            bot: HarnessBotCapabilities(separateInstructions: true, detectsCompaction: true, turnsOffMemoryPerSession: true,
                                        turnsOffConnectors: true, blocksShellAndWebExfiltration: true, drawsImages: true,
                                        keepsWorkspaceReadOnly: true),
            globalInstructions: HarnessGlobalInstructions(configFolder: ".codex", files: ["AGENTS.override.md", "AGENTS.md"])
        ),
        HarnessDescriptor(
            id: .claudeCode,
            displayName: "Claude Code",
            shortName: "Claude",
            symbolName: "sparkles",
            transport: .claudeStreamJSON,
            executableName: "claude",
            launchArguments: [],
            relativeExecutablePaths: [".local/bin/claude"],
            websiteURL: URL(string: "https://www.anthropic.com/claude-code")!,
            vendor: "anthropic",
            bot: HarnessBotCapabilities(separateInstructions: true, detectsCompaction: true, turnsOffMemoryPerSession: true,
                                        turnsOffConnectors: true, blocksShellAndWebExfiltration: true,
                                        keepsWorkspaceReadOnly: true),
            globalInstructions: HarnessGlobalInstructions(configFolder: ".claude", files: ["CLAUDE.md"])
        ),
        HarnessDescriptor(
            id: .museCode,
            displayName: "Muse Code",
            shortName: "Muse",
            symbolName: "infinity",
            transport: .msp,
            executableName: "muse",
            launchArguments: ["serve"],
            relativeExecutablePaths: [".local/bin/muse"],
            websiteURL: URL(
                string: "https://developer.meta.com/ai/resources/blog/build-with-muse-code/"
            )!,
            repositoryURL: URL(string: "https://github.com/meta-models/muse-code-sdk")!,
            vendor: "meta"
        ),
        HarnessDescriptor(
            id: .openCode,
            displayName: "OpenCode",
            shortName: "OpenCode",
            symbolName: "chevron.left.forwardslash.chevron.right",
            transport: .acp,
            executableName: "opencode",
            launchArguments: ["acp"],
            relativeExecutablePaths: [".opencode/bin/opencode", ".local/bin/opencode"],
            websiteURL: URL(string: "https://opencode.ai/")!,
            vendor: "opencode"
        ),
        HarnessDescriptor(
            id: .cursorAgent,
            displayName: "Cursor Agent",
            shortName: "Cursor",
            symbolName: "cursorarrow.motionlines",
            transport: .cursorStreamJSON,
            executableName: "cursor-agent",
            launchArguments: ["--print", "--output-format", "stream-json"],
            relativeExecutablePaths: [".local/bin/cursor-agent"],
            websiteURL: URL(string: "https://cursor.com/cli")!,
            isLegacy: true,
            vendor: "cursor"
        ),
        HarnessDescriptor(
            id: .antigravityCLI,
            displayName: "Antigravity CLI",
            shortName: "Antigravity",
            symbolName: "arrow.up.and.down.and.arrow.left.and.right",
            transport: .acp,
            executableName: "agy",
            launchArguments: ["acp"],
            relativeExecutablePaths: [".local/bin/agy"],
            websiteURL: URL(string: "https://antigravity.google/docs/cli/getting-started")!,
            vendor: "google",
            bot: HarnessBotCapabilities(separateInstructions: true, detectsCompaction: true, turnsOffMemoryPerSession: false,
                                        turnsOffConnectors: true, blocksShellAndWebExfiltration: true, drawsImages: true,
                                        keepsWorkspaceReadOnly: true),
            globalInstructions: HarnessGlobalInstructions(configFolder: ".gemini", files: ["GEMINI.md"])
        ),
        HarnessDescriptor(
            id: .kimiCode,
            displayName: "Kimi Code",
            shortName: "Kimi",
            symbolName: "moon.stars",
            transport: .acp,
            executableName: "kimi",
            launchArguments: ["acp"],
            relativeExecutablePaths: [".kimi-code/bin/kimi", ".local/bin/kimi"],
            websiteURL: URL(string: "https://www.kimi.com/code/docs/en/")!,
            vendor: "moonshot"
        ),
        HarnessDescriptor(
            id: .grokBuild,
            displayName: "Grok Build",
            shortName: "Grok",
            symbolName: "bolt",
            transport: .acp,
            executableName: "grok",
            launchArguments: ["agent", "stdio"],
            relativeExecutablePaths: [".grok/bin/grok", ".local/bin/grok"],
            websiteURL: URL(string: "https://docs.grok.com/build")!,
            vendor: "xai",
            bot: HarnessBotCapabilities(separateInstructions: true, detectsCompaction: false, turnsOffMemoryPerSession: false,
                                        turnsOffConnectors: false, blocksShellAndWebExfiltration: false)
        ),
        HarnessDescriptor(
            id: .hermes,
            displayName: "Hermes Agent",
            shortName: "Hermes",
            symbolName: "wand.and.stars",
            transport: .acp,
            executableName: "hermes",
            launchArguments: ["acp"],
            relativeExecutablePaths: [".local/bin/hermes",
                                      HarnessCatalog.virtualEnvironmentProgram(".hermes/hermes-agent/venv", "hermes")],
            websiteURL: URL(string: "https://hermes-agent.nousresearch.com/")!,
            repositoryURL: URL(string: "https://github.com/NousResearch/hermes-agent")!,
            role: .personalAgent,
            vendor: "nous-research"
        ),
        HarnessDescriptor(
            id: .kiroCLI,
            displayName: "Kiro CLI",
            shortName: "Kiro",
            symbolName: "cloud",
            transport: .acp,
            executableName: "kiro-cli",
            launchArguments: ["acp", "--agent-engine", "v3"],
            relativeExecutablePaths: [".local/bin/kiro-cli"],
            websiteURL: URL(string: "https://kiro.dev/docs/cli/")!,
            vendor: "amazon"
        ),
        HarnessDescriptor(
            id: .pi,
            displayName: "Pi",
            shortName: "Pi",
            symbolName: "number",
            transport: .piRPC,
            executableName: "pi",
            launchArguments: ["--mode", "rpc"],
            relativeExecutablePaths: [".local/bin/pi", ".bun/bin/pi"],
            websiteURL: URL(string: "https://pi.dev/")!,
            vendor: "pi",
            bot: HarnessBotCapabilities(separateInstructions: true, detectsCompaction: false, turnsOffMemoryPerSession: false,
                                        turnsOffConnectors: false, blocksShellAndWebExfiltration: false)
        )
    ]

    static let retired: Set<HarnessKind> = [
        HarnessKind(rawValue: "gemini-cli"),
        HarnessKind(rawValue: "gajae-code"),
        HarnessKind(rawValue: "deep-agents-code"),
        HarnessKind(rawValue: "oh-my-pi")
    ]

    static func virtualEnvironmentProgram(_ environment: String, _ name: String) -> String {
        #if os(Windows)
        environment + "/Scripts/" + name
        #else
        environment + "/bin/" + name
        #endif
    }

    private static let descriptorsByID = Dictionary(
        uniqueKeysWithValues: builtIns.map { ($0.id, $0) }
    )

    static func descriptor(for id: HarnessKind) -> HarnessDescriptor? {
        descriptorsByID[id]
    }

    static func harness(named name: String) -> HarnessKind? {
        let name = name.trimmingCharacters(in: .whitespaces)
        if descriptor(for: HarnessKind(rawValue: name)) != nil { return HarnessKind(rawValue: name) }
        let matches = builtIns.filter { descriptor in
            [descriptor.displayName, descriptor.shortName, descriptor.executableName]
                .contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        return matches.count == 1 ? matches[0].id : nil
    }
}
