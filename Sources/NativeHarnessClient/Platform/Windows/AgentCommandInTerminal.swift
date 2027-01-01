import Foundation

struct AgentCommandInTerminal: Equatable {
    let script: String
    let needsBash: Bool

    private static let unixTools: Set<String> = [
        "chmod", "cp", "curl", "grep", "ls", "mkdir", "mv", "rm", "sed", "ssh", "tar", "wget"
    ]
    private static let sharedTools = TerminalCodeBlockCommand.commonTools.subtracting(unixTools)

    init?(_ command: ConversationCommand) {
        let inner = command.shell == nil ? CodexShellCommand.innerScript(of: command.command) : nil
        let script = (inner ?? command.command).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty else { return nil }
        let isForBash = command.shell == .bash || inner != nil && CodexShellCommand.namesUnixShell(command.command)
        needsBash = isForBash && !Self.readsTheSameInPowerShell(script)
        let namesProgram = inner == nil && command.shell == nil && (script.hasPrefix("'") || script.hasPrefix("\""))
        self.script = namesProgram ? "& " + script : script
    }

    init?(language: String?, code: String) {
        let name = TerminalCodeBlockCommand.name(of: language)
        let isForCommandPrompt = Self.commandPrompts.contains(name)
        if isForCommandPrompt || Self.showsPowerShell(code, in: name) {
            guard let script = isForCommandPrompt ? Self.commandPromptScript(code) : Self.scriptAfterPrompts(code)
            else { return nil }
            needsBash = false
            self.script = script
            return
        }
        guard let script = TerminalCodeBlockCommand.command(language: language, code: code) else { return nil }
        let isForPowerShell = TerminalCodeBlockCommand.powerShells.contains(name)
        needsBash = !isForPowerShell && !Self.readsTheSameInPowerShell(script)
        self.script = script
    }

    private static func showsPowerShell(_ code: String, in language: String) -> Bool {
        let languages = TerminalCodeBlockCommand.powerShells.union(TerminalCodeBlockCommand.sessionLanguages)
            .union(TerminalCodeBlockCommand.plainLanguages)
        return languages.contains(language) && !commandsAfterPrompts(code).isEmpty
    }

    private static func commandsAfterPrompts(_ code: String) -> [String] {
        code.linesAtLineFeeds.compactMap { line in
            line.withoutTrailingReturn.wholeMatch(of: /(?:\([^)]*\) )?PS(?: [^>]*)?> ?(.*)/)
                .map { $0.1.trimmingCharacters(in: .whitespaces) }
        }.filter { !$0.isEmpty }
    }

    private static func scriptAfterPrompts(_ code: String) -> String? {
        let commands = commandsAfterPrompts(code)
        guard !code.linesAtLineFeeds.contains(where: { $0.hasPrefix(">>") }), !commands.contains(where: goesOn),
              TerminalCodeBlockCommand.hasOnlyVisibleLetters(code) else { return nil }
        return commands.joined(separator: "\n")
    }

    private static func goesOn(_ command: String) -> Bool {
        ["`", "|", "{", "(", "[", ",", "=", "+", "&&", "-and", "-or", "@\"", "@'"].contains { command.hasSuffix($0) }
            || ["\"", "'"].contains { quote in command.count { String($0) == quote } % 2 == 1 }
    }

    private static let commandPrompts: Set<String> = ["cmd", "bat", "batch", "dos"]
    private static let lastsOnlyInside: Set<String> = [
        "call", "cd", "chdir", "doskey", "endlocal", "exit", "goto", "path", "popd", "prompt", "pushd", "rem", "set",
        "setlocal", "title"
    ]

    private static func commandPromptScript(_ code: String) -> String? {
        let lines = code.linesAtLineFeeds.map { $0.withoutTrailingReturn.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count == 1, TerminalCodeBlockCommand.hasOnlyVisibleLetters(code) else { return nil }
        guard let line = afterCommandPrompt(lines[0]) else { return nil }
        if readsTheSameInPowerShell(line) { return line }
        guard let name = line.split(whereSeparator: { " =".contains($0) }).first?.lowercased(), !changesItsOwnPrompt(name),
              !name.hasPrefix("@"), !name.hasPrefix(":"), !line.contains("\""), !line.hasSuffix("^"),
              line.firstMatch(of: /%[%~*0-9]/) == nil else { return nil }
        return "cmd /c " + PowerShellText.literal(line)
    }

    private static func afterCommandPrompt(_ line: String) -> String? {
        guard let parts = line.wholeMatch(of: /((?:[A-Za-z]:\\[^>"|&<]*)?)> ?(.*)/) else { return line }
        let sendsOutput = parts.1.hasSuffix(" ") || parts.1.contains("/")
            || parts.1.firstMatch(of: /\.(?i:exe|com|cmd|bat|ps1)\b/) != nil
        if sendsOutput { return line }
        let command = String(parts.2)
        return command.prefixMatch(of: /[^\s.>]+(?:\s|$)/) == nil ? nil : command
    }

    private static func changesItsOwnPrompt(_ name: String) -> Bool {
        lastsOnlyInside.contains(name) || name.wholeMatch(of: /[a-z]:|(?:.*[\\\/])?activate(?:\.bat)?/) != nil
    }

    func text(bash: String?, terminal: String) -> String? {
        guard needsBash else { return script }
        guard let bash else { return nil }
        let losesQuotes = ExecutableLookup.current.programName(of: terminal).lowercased() == "powershell"
        return "& \(PowerShellText.literal(bash)) -c \(PowerShellText.typed(losesQuotes ? Self.keepingQuotes(script) : script))"
    }

    private static func readsTheSameInPowerShell(_ script: String) -> Bool {
        script.linesAtLineFeeds.allSatisfy { line in
            let call = line.trimmingCharacters(in: .whitespaces)
            guard let tool = call.split(separator: " ").first else { return true }
            return sharedTools.contains(String(tool)) && hasOnlyPlainWords(call)
        }
    }

    private static func keepingQuotes(_ text: String) -> String {
        let quoted = WindowsCommandLine.quoted(text)
        return quoted == text ? text : String(quoted.dropFirst().dropLast())
    }

    private static func hasOnlyPlainWords(_ call: String) -> Bool {
        let plain = /[a-z0-9]+(?: +(?:-{0,2}[\w.][\w.~@+=:\/\-]*|(["'])[\w.][\w.~@+=:\/ \-]*\1))*/
        let splitOption = /\ -[^\- ][^ ]*[.:\/]/
        let unixPath = /[=:]~|=\/|[\w.~@+=\/\-]{2}:\/(?!\/[^\/])/
        return call.wholeMatch(of: plain) != nil && call.firstMatch(of: splitOption) == nil
            && call.firstMatch(of: unixPath) == nil
    }
}

enum WindowsGitBash {
    struct Search {
        static let pause: Duration = .seconds(30)
        private var found: String?
        private var lastLook: ContinuousClock.Instant?

        mutating func program(now: ContinuousClock.Instant = .now, look: () -> String? = { WindowsGitBash.program() }) -> String? {
            if let found { return found }
            if let lastLook, now - lastLook < Self.pause { return nil }
            lastLook = now
            found = look()
            return found
        }
    }

    @MainActor private static var search = Search()

    @MainActor static var installed: String? { search.program() }

    struct Need: Equatable {
        var words: String
        var isUrgent: Bool
    }

    @MainActor static func need(of harness: HarnessKind) -> Need? {
        installed == nil ? need(of: harness, environment: RuntimeProcessEnvironment.app) : nil
    }

    static func need(of harness: HarnessKind, environment: [String: String], lookup: ExecutableLookup = .current) -> Need? {
        switch harness {
        case .kimiCode where lookup.value(of: "KIMI_SHELL_PATH", in: environment)?.isEmpty == false: return nil
        case .pi where hasOwnBash(environment, lookup): return nil
        case .kimiCode, .pi:
            return Need(words: L10n.format("%@ runs its commands in Git Bash, which isn't on this PC. Install Git for Windows from git-scm.com first.",
                                           harness.displayName), isUrgent: true)
        case .claudeCode:
            return Need(words: L10n.string("Without Git for Windows, Claude Code runs its commands in PowerShell, and hooks written for bash can fail."),
                        isUrgent: false)
        default: return nil
        }
    }

    private static func hasOwnBash(_ environment: [String: String], _ lookup: ExecutableLookup) -> Bool {
        guard let bash = lookup.find("bash", inSearchPath: quickPath(in: environment, lookup)) else { return false }
        let windows = lookup.value(of: "SystemRoot", in: environment) ?? "C:\\Windows"
        return !PathRules.windows.isInside(lookup.nativePath(bash), folder: windows)
    }

    static func quickPath(in environment: [String: String], _ lookup: ExecutableLookup) -> String {
        lookup.folders(in: lookup.searchPath(in: environment)).filter { DiskLook.isQuick($0) }.joined(separator: ";")
    }

    static func program(environment: [String: String] = RuntimeProcessEnvironment.app,
                        lookup: ExecutableLookup = .current) -> String? {
        var candidates: [URL] = []
        if let named = lookup.value(of: "CLAUDE_CODE_GIT_BASH_PATH", in: environment), !named.isEmpty {
            candidates.append(URL(filePath: named))
        }
        if var folder = lookup.find("git", inSearchPath: quickPath(in: environment, lookup))?.deletingLastPathComponent() {
            for _ in 0..<3 {
                folder = folder.deletingLastPathComponent()
                candidates.append(folder.appending(path: "bin/bash.exe"))
            }
        }
        for (variable, path) in [("ProgramFiles", "Git/bin/bash.exe"), ("LOCALAPPDATA", "Programs/Git/bin/bash.exe")] {
            guard let folder = lookup.value(of: variable, in: environment) else { continue }
            candidates.append(URL(filePath: folder, directoryHint: .isDirectory).appending(path: path))
        }
        return candidates.first { lookup.isProgram($0) }.map(lookup.nativePath)
    }
}
