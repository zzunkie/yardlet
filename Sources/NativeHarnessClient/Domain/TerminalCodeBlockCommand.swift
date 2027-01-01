import Foundation

enum TerminalCodeBlockCommand {
    private static let unixShells: Set<String> = ["sh", "bash", "zsh", "shell", "shellscript", "terminal"]
    static let powerShells: Set<String> = ["powershell", "pwsh", "ps1"]
    static let plainLanguages: Set<String> = ["", "text", "plaintext", "txt"]
    static let sessionLanguages: Set<String> = ["console", "shell-session"]
#if os(Windows)
    static let shellLanguages = unixShells.union(powerShells)
#else
    static let shellLanguages = unixShells
#endif

#if os(Windows)
    static let commonTools = everywhere.union(["choco", "dotnet", "scoop", "winget"])
#else
    static let commonTools = everywhere
#endif

    private static let everywhere: Set<String> = [
        "aws", "brew", "bun", "bunx", "cargo", "cd", "chmod", "claude", "cp", "curl", "deno", "docker", "gcloud",
        "gh", "git", "grep", "kubectl", "ls", "mkdir", "mv", "node", "npm", "npx", "pip", "pip3", "pnpm", "python",
        "python3", "rg", "rm", "sed", "ssh", "tar", "uv", "wget", "yarn"
    ]

    static func name(of language: String?) -> String {
        (language ?? "").split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
    }

    static func command(language: String?, code: String) -> String? {
        let language = name(of: language)
        guard !hasHiddenCharacters(code) else { return nil }
        let lines = code.linesAtLineFeeds.map(\.withoutTrailingReturn)
        let firstLine = lines.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        let command: String?
        if sessionLanguages.contains(language) || firstLine.hasPrefix("$ ") {
            guard shellLanguages.contains(language) || sessionLanguages.contains(language)
                    || plainLanguages.contains(language) else { return nil }
            let commands = promptedCommands(lines)
            if plainLanguages.contains(language) || powerShells.contains(language),
               !commands.allSatisfy(readsAsCommand) { return nil }
            command = commands.isEmpty ? nil : commands.joined(separator: "\n")
        } else if shellLanguages.contains(language) {
            command = lines.joined(separator: "\n")
        } else if plainLanguages.contains(language) {
            let commands = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            command = !commands.isEmpty && commands.allSatisfy(readsAsCommand) ? commands.joined(separator: "\n") : nil
        } else {
            command = nil
        }
        guard let command else { return nil }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func hasOnlyVisibleLetters(_ code: String) -> Bool { !hasHiddenCharacters(code) }

    private static func promptedCommands(_ lines: [String]) -> [String] {
        var commands: [String] = []
        var continues = false
        for line in lines {
            if line.hasPrefix("$ ") {
                commands.append(String(line.dropFirst(2)))
            } else if let last = commands.last, continues || (line.hasPrefix("> ") && isOpen(last)) {
                commands[commands.count - 1] = last + "\n" + (line.hasPrefix("> ") ? String(line.dropFirst(2)) : line)
            } else {
                continues = false
                continue
            }
            continues = commands[commands.count - 1].hasSuffix("\\")
        }
        return commands
    }

    private static func isOpen(_ command: String) -> Bool {
        command.filter { $0 == "'" }.count % 2 == 1 || command.filter { $0 == "\"" }.count % 2 == 1
    }

    static func readsAsCommand(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard !line.contains(where: { "|&;<>()`$\\".contains($0) }) else { return false }
        var words = line.split(separator: " ").map(String.init)
        if words.first == "sudo" { words.removeFirst() }
        while let word = words.first, let equals = word.firstIndex(of: "="), equals != word.startIndex,
              word[..<equals].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            words.removeFirst()
        }
        guard let tool = words.first else { return false }
        return tool.hasPrefix("./") || commonTools.contains(tool)
    }

    private static func hasHiddenCharacters(_ code: String) -> Bool {
        code.unicodeScalars.contains { scalar in
            if scalar == "\n" || scalar == "\t" || scalar == "\r" { return false }
            switch scalar.properties.generalCategory {
            case .format, .control, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: return true
            default: return false
            }
        }
    }
}
