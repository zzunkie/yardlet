import Foundation

enum CLIInstallRecipe: Equatable, Sendable {
    case homebrewCask(String)
    case homebrewFormula(String)
    case script(URL, shell: Shell)
    case powerShell(URL)
    case winget(String)

    enum Shell: String, Sendable {
        case bash, sh
    }

    var tool: String {
        switch self {
        case .homebrewCask, .homebrewFormula: "brew"
        case .script: "curl"
        case .powerShell: "powershell"
        case .winget: "winget"
        }
    }

    var arguments: [String] {
        switch self {
        case let .homebrewCask(token): ["install", "--cask", token]
        case let .homebrewFormula(name): ["install", name]
        case let .script(url, shell): ["-c", "set -o pipefail; curl -fsSL \(url.absoluteString) | \(shell.rawValue)"]
        case .powerShell: Self.powerShellArguments(commandText)
        case let .winget(id): ["install", "--exact", "--id", id, "--source", "winget"]
        }
    }

    static func powerShellArguments(_ command: String) -> [String] {
        ["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", command]
    }

    var commandText: String {
        switch self {
        case let .script(url, shell): "curl -fsSL \(url.absoluteString) | \(shell.rawValue)"
        case let .powerShell(url): "irm \(url.absoluteString) | iex"
        default: ([tool] + arguments).joined(separator: " ")
        }
    }

    var title: String {
        switch self {
        case .homebrewCask, .homebrewFormula: "Homebrew"
        case .script, .powerShell: L10n.string("Official installer")
        case .winget: "WinGet"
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
    static func recipes(for harness: HarnessKind, lookup: ExecutableLookup = .current) -> [CLIInstallRecipe] {
        guard let descriptor = HarnessCatalog.descriptor(for: harness), !descriptor.isLegacy else { return [] }
        return lookup.isWindows ? windowsRecipes(for: harness) : posixRecipes(for: harness)
    }

    private static func windowsRecipes(for harness: HarnessKind) -> [CLIInstallRecipe] {
        switch harness {
        case .codex: [powerShell("https://chatgpt.com/codex/install.ps1")]
        case .claudeCode: [powerShell("https://claude.ai/install.ps1"), .winget("Anthropic.ClaudeCode")]
        case .museCode: [powerShell("https://dev.meta.ai/install.ps1")]
        case .antigravityCLI: [powerShell("https://antigravity.google/cli/install.ps1")]
        case .kimiCode: [powerShell("https://code.kimi.ai/kimi-code/install.ps1")]
        case .grokBuild: [powerShell("https://x.ai/cli/unified/install.ps1")]
        case .hermes: [powerShell("https://hermes-agent.nousresearch.com/install.ps1")]
        case .kiroCLI: [powerShell("https://cli.kiro.dev/install.ps1")]
        case .pi: [powerShell("https://pi.dev/install.ps1")]
        default: []
        }
    }

    private static func posixRecipes(for harness: HarnessKind) -> [CLIInstallRecipe] {
        switch harness {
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

    private static func powerShell(_ address: String) -> CLIInstallRecipe {
        .powerShell(URL(string: address)!)
    }

    static func options(
        for harness: HarnessKind,
        lookup: ExecutableLookup = .current,
        tool: (String) -> URL? = { localTool(named: $0) }
    ) -> [CLIInstallOption] {
        let available = recipes(for: harness, lookup: lookup).compactMap { recipe -> CLIInstallOption? in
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
        guard !lookup.isWindows else {
            return windowsTool(named: name, environment: ProcessInfo.processInfo.environment, lookup: lookup)
        }
        return RuntimeProcessEnvironment.searchDirectories(home: home, lookup: lookup).lazy
            .compactMap { lookup.program(at: $0.appending(path: name)) }
            .first
    }

    static func windowsTool(named name: String, environment: [String: String], lookup: ExecutableLookup,
                            fileManager: FileManager = .default) -> URL? {
        func folder(_ variable: String, _ path: String) -> URL? {
            lookup.value(of: variable, in: environment).flatMap { $0.isEmpty ? nil : URL(filePath: $0).appending(path: path) }
        }
        switch name {
        case "powershell":
            return folder("SystemRoot", "System32/WindowsPowerShell/v1.0/powershell")
                .flatMap { lookup.program(at: $0, fileManager: fileManager) }
        case "pwsh", "winget":
            guard let aliases = folder("LOCALAPPDATA", "Microsoft/WindowsApps"),
                  let names = try? fileManager.contentsOfDirectory(atPath: aliases.path(percentEncoded: false))
            else { return nil }
            return names.first { $0.lowercased() == name + ".exe" }.map { aliases.appending(path: $0) }
        default:
            return nil
        }
    }
}

private extension CLIInstallOption {
    var usesHomebrew: Bool { recipe.tool == "brew" }
}
