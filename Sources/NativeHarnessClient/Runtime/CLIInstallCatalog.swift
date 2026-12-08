import Foundation

enum CLIInstallRecipe: Equatable, Sendable {
    case homebrewCask(String)
    case homebrewFormula(String)
    case script(URL, shell: Shell)

    enum Shell: String, Sendable {
        case bash, sh
    }

    var tool: String {
        switch self {
        case .homebrewCask, .homebrewFormula: "brew"
        case .script: "curl"
        }
    }

    var arguments: [String] {
        switch self {
        case let .homebrewCask(token): ["install", "--cask", token]
        case let .homebrewFormula(name): ["install", name]
        case let .script(url, shell): ["-c", "set -o pipefail; curl -fsSL \(url.absoluteString) | \(shell.rawValue)"]
        }
    }

    var commandText: String {
        switch self {
        case let .script(url, shell): "curl -fsSL \(url.absoluteString) | \(shell.rawValue)"
        default: ([tool] + arguments).joined(separator: " ")
        }
    }

    var title: String {
        switch self {
        case .homebrewCask, .homebrewFormula: "Homebrew"
        case .script: L10n.string("Official installer")
        }
    }
}

struct CLIInstallOption: Identifiable, Equatable, Sendable {
    let harness: HarnessKind
    let recipe: CLIInstallRecipe
    let executableURL: URL
    let arguments: [String]

    var id: String { recipe.commandText }
    var commandText: String { recipe.commandText }
    var title: String { recipe.title }

    var command: AccountInteractiveCommand {
        AccountInteractiveCommand(executableURL: executableURL, arguments: arguments, initialInput: nil,
            environment: ["HOMEBREW_NO_ENV_HINTS": "1"],
            startupMessage: "$ \(commandText)\n", operation: .install, interaction: .terminalRequired)
    }
}

enum CLIInstallCatalog {
    static func recipes(for harness: HarnessKind) -> [CLIInstallRecipe] {
        guard let descriptor = HarnessCatalog.descriptor(for: harness), !descriptor.isLegacy else { return [] }
        return switch harness {
        case .codex: [script("https://chatgpt.com/codex/install.sh", .sh), .homebrewCask("codex")]
        case .claudeCode: [script("https://claude.ai/install.sh"), .homebrewCask("claude-code")]
        case .museCode: [script("https://dev.meta.ai/install.sh")]
        case .openCode: [script("https://opencode.ai/v2/install"), .homebrewFormula("anomalyco/tap/opencode-v2")]
        case .antigravityCLI: [script("https://antigravity.google/cli/install.sh")]
        case .kimiCode: [script("https://code.kimi.ai/kimi-code/install.sh")]
        case .grokBuild: [script("https://x.ai/cli/unified/install.sh")]
        case .hermes: [script("https://hermes-agent.nousresearch.com/install.sh")]
        case .kiroCLI: [script("https://cli.kiro.dev/install"), .homebrewCask("kiro-cli")]
        case .pi: [script("https://pi.dev/install.sh", .sh)]
        default: []
        }
    }

    private static func script(_ address: String, _ shell: CLIInstallRecipe.Shell = .bash) -> CLIInstallRecipe {
        .script(URL(string: address)!, shell: shell)
    }

    static func options(
        for harness: HarnessKind,
        tool: (String) -> URL? = { localTool(named: $0) }
    ) -> [CLIInstallOption] {
        let available = recipes(for: harness).compactMap { recipe -> CLIInstallOption? in
            guard let program = tool(recipe.tool) else { return nil }
            if case .script = recipe {
                guard let bash = systemBash ?? tool("bash") else { return nil }
                return CLIInstallOption(harness: harness, recipe: recipe, executableURL: bash, arguments: recipe.arguments)
            }
            return CLIInstallOption(harness: harness, recipe: recipe, executableURL: program, arguments: recipe.arguments)
        }
        return available.filter(\.usesHomebrew) + available.filter { !$0.usesHomebrew }
    }

    static let systemBash: URL? = ExecutableLookup.current.program(at: URL(filePath: "/bin/bash"))

    static func localTool(
        named name: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        lookup: ExecutableLookup = .current
    ) -> URL? {
        guard !lookup.isWindows else { return nil }
        return RuntimeProcessEnvironment.searchDirectories(home: home, lookup: lookup).lazy
            .compactMap { lookup.program(at: $0.appending(path: name)) }
            .first
    }
}

private extension CLIInstallOption {
    var usesHomebrew: Bool { recipe.tool == "brew" }
}
