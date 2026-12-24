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

    func text(bash: String?, terminal: String) -> String? {
        guard needsBash else { return script }
        guard let bash else { return nil }
        let losesQuotes = ExecutableLookup.current.programName(of: terminal).lowercased() == "powershell"
        return "& \(Self.literal(bash)) -c \(Self.literal(losesQuotes ? Self.keepingQuotes(script) : script))"
    }

    private static func readsTheSameInPowerShell(_ script: String) -> Bool {
        script.linesAtLineFeeds.allSatisfy { line in
            let call = line.trimmingCharacters(in: .whitespaces)
            guard let tool = call.split(separator: " ").first else { return true }
            return sharedTools.contains(String(tool)) && hasOnlyPlainWords(call)
        }
    }

    private static func literal(_ text: String) -> String {
        "'" + text.map { "'\u{2018}\u{2019}\u{201A}\u{201B}".contains($0) ? "\($0)\($0)" : String($0) }.joined() + "'"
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
    static let installed = program()

    static func program(environment: [String: String] = RuntimeProcessEnvironment.app,
                        lookup: ExecutableLookup = .current) -> String? {
        var candidates: [URL] = []
        if let named = lookup.value(of: "CLAUDE_CODE_GIT_BASH_PATH", in: environment), !named.isEmpty {
            candidates.append(URL(filePath: named))
        }
        if var folder = lookup.find("git", inSearchPath: lookup.searchPath(in: environment))?.deletingLastPathComponent() {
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
