import Foundation
import YardletAgentTools

struct ConversationLineWords: Equatable, Sendable {
    var leading: String
    var verb: String
    var trailing: String

    init(leading: String = "", verb: String, trailing: String = "") {
        self.leading = leading
        self.verb = verb
        self.trailing = trailing
    }

    var text: String {
        [leading, verb, trailing].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func filling(_ template: String, _ arguments: [String] = []) -> ConversationLineWords {
        let open = "<verb>", close = "</verb>"
        guard let start = template.range(of: open),
              let end = template.range(of: close, range: start.upperBound..<template.endIndex) else {
            return ConversationLineWords(verb: fill(template, arguments))
        }
        var used = 0
        func part(_ text: Substring) -> String {
            let text = String(text)
            let unnumbered = text.components(separatedBy: "%@").count - 1
            let filled = fill(text, Array(arguments.dropFirst(text.contains("$@") ? 0 : used)))
            used += unnumbered
            return filled.trimmingCharacters(in: .whitespaces)
        }
        return ConversationLineWords(
            leading: part(template[..<start.lowerBound]),
            verb: part(template[start.upperBound..<end.lowerBound]),
            trailing: part(template[end.upperBound...])
        )
    }

    private static func fill(_ text: String, _ arguments: [String]) -> String {
        guard text.contains("%") else { return text }
        return String(format: text, arguments: arguments.map { $0 as NSString })
    }
}

enum ConversationCommandAction: Equatable, Sendable {
    case read(name: String, path: String?, command: String)
    case listFiles(path: String?, command: String)
    case search(query: String?, path: String?, command: String)
    case unknown(command: String)

    static func actions(from values: [JSONValue]) -> [ConversationCommandAction] {
        values.compactMap { value in
            let command = value["command"]?.stringValue ?? ""
            let path = value["path"]?.stringValue
            switch value["type"]?.stringValue {
            case "read":
                return .read(name: value["name"]?.stringValue ?? path ?? "", path: path, command: command)
            case "listFiles":
                return .listFiles(path: path, command: command)
            case "search":
                return .search(query: value["query"]?.stringValue, path: path, command: command)
            case nil:
                return nil
            default:
                return .unknown(command: command)
            }
        }
    }

    var isExploration: Bool {
        if case .unknown = self { return false }
        return true
    }
}

enum CodexShellCommand {
    private static let shells = ["/bin/zsh", "/bin/bash", "zsh", "bash"]

    private static let powerShells: Set<String> = ["powershell", "powershell.exe", "pwsh", "pwsh.exe"]
    private static let powerShellOutputPrefix = "try { [Console]::OutputEncoding=[System.Text.Encoding]::UTF8 } catch {}\n"

    static func innerScript(of command: String) -> String? {
        for shell in shells {
            let prefix = shell + " -lc "
            guard command.hasPrefix(prefix) else { continue }
            return literalWord(command.dropFirst(prefix.count))
        }
        return powerShellScript(of: command)
    }

    static func namesUnixShell(_ command: String) -> Bool {
        shells.contains { command.hasPrefix($0 + " -lc ") }
    }

    private static func powerShellScript(of command: String) -> String? {
        guard let (shell, options) = leadingWord(command[...]),
              powerShells.contains(shell.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last?.lowercased() ?? "") else {
            return nil
        }
        var rest = options
        while let (option, following) = leadingWord(rest) {
            switch option.lowercased() {
            case "-nologo", "-noprofile":
                rest = following
            case "-command", "-c":
                guard let script = literalWord(following) else { return nil }
                return script.hasPrefix(powerShellOutputPrefix) ? String(script.dropFirst(powerShellOutputPrefix.count)) : script
            default:
                return nil
            }
        }
        return nil
    }

    private static func leadingWord(_ text: Substring) -> (word: String, rest: Substring)? {
        var quote: Character?
        for index in text.indices {
            let character = text[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == " " {
                return literalWord(text[..<index]).map { ($0, text[text.index(after: index)...]) }
            }
        }
        return nil
    }

    static func displayed(_ command: String) -> String {
        innerScript(of: command) ?? command
    }

    private static func literalWord(_ word: Substring) -> String? {
        guard !word.isEmpty else { return nil }
        var result = ""
        var index = word.startIndex
        while index < word.endIndex {
            let character = word[index]
            switch character {
            case "'":
                guard let close = word[word.index(after: index)...].firstIndex(of: "'") else { return nil }
                result += word[word.index(after: index)..<close]
                index = word.index(after: close)
            case "\"":
                var cursor = word.index(after: index)
                var closed = false
                while cursor < word.endIndex {
                    let inner = word[cursor]
                    if inner == "\"" {
                        closed = true
                        break
                    }
                    if inner == "$" || inner == "`" { return nil }
                    if inner == "\\" {
                        let next = word.index(after: cursor)
                        guard next < word.endIndex else { return nil }
                        let escaped = word[next]
                        switch escaped {
                        case "$", "`", "\"", "\\": result.append(escaped)
                        case "\n": break
                        default: result.append("\\"); result.append(escaped)
                        }
                        cursor = word.index(after: next)
                        continue
                    }
                    result.append(inner)
                    cursor = word.index(after: cursor)
                }
                guard closed else { return nil }
                index = word.index(after: cursor)
            case "\\":
                let next = word.index(after: index)
                guard next < word.endIndex else { return nil }
                if word[next] != "\n" { result.append(word[next]) }
                index = word.index(after: next)
            default:
                guard plainCharacters.contains(character) else { return nil }
                result.append(character)
                index = word.index(after: index)
            }
        }
        return result.isEmpty ? nil : result
    }

    private static let plainCharacters = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-"
    )
}

enum ConversationLineWording {
    static func thoughtTitle(isStreaming: Bool, newDesign: Bool = NewDesign.isOn) -> String {
        if newDesign { return L10n.string("conversation.thinking") }
        return isStreaming ? L10n.string("Thinking") : L10n.string("Thought process")
    }

    typealias Localize = (String) -> String

    private static let subjectLimit = 400

    static func command(
        _ command: ConversationCommand,
        phase: ConversationItemPhase,
        harness: HarnessKind,
        localize: Localize = { L10n.string($0) }
    ) -> [ConversationLineWords] {
        if let words = command.words { return words }
        switch harness {
        case .codex:
            if command.status.lowercased() == "declined" {
                let shown = oneLine(CodexShellCommand.displayed(command.command))
                return [shown.isEmpty ? ConversationLineWords.filling(localize("codex.row.deniedCommand"), [])
                    : ConversationLineWords.filling(localize("codex.row.denied"), [shown])]
            }
            let actions = command.actions.isEmpty ? [.unknown(command: command.command)] : command.actions
            return actions.map { codex($0, phase: phase, localize: localize) }
        case .claudeCode:
            return [markingStop(claudeShell(command, phase: phase, localize: localize), phase: phase, localize: localize)]
        default:
            return [ConversationLineWords(verb: plainCommandVerb(phase, localize: localize),
                                          trailing: firstLine(command.command))]
        }
    }

    static func showsWholeCommand(_ command: ConversationCommand, words: [ConversationLineWords]) -> Bool {
        words.count == 1 && (words[0].trailing == command.command || words[0].leading == command.command)
    }

    static func codex(
        _ action: ConversationCommandAction,
        phase: ConversationItemPhase,
        localize: Localize = { L10n.string($0) }
    ) -> ConversationLineWords {
        let running = phase == .running
        func words(_ key: String, _ arguments: String...) -> ConversationLineWords {
            ConversationLineWords.filling(localize(key), arguments)
        }
        switch action {
        case let .read(name, path, _):
            let target = codexPath(name.isEmpty ? path ?? "" : name)
            return words(running ? "codex.row.reading" : "codex.row.read", target)
        case let .search(query, path, _):
            let query = query.flatMap { $0.isEmpty ? nil : $0 }
            let path = path.map(codexPath).flatMap { $0.isEmpty ? nil : $0 }
            switch (query, path) {
            case let (query?, path?):
                return words(running ? "codex.row.searchingForIn" : "codex.row.searchedForIn", query, path)
            case let (query?, nil):
                return words(running ? "codex.row.searchingFor" : "codex.row.searchedFor", query)
            default:
                return words(running ? "codex.row.searchingFiles" : "codex.row.searchedFiles")
            }
        case let .listFiles(path, _):
            if let path = path.map(codexPath), !path.isEmpty {
                return words(running ? "codex.row.listingIn" : "codex.row.listedIn", path)
            }
            return words(running ? "codex.row.listing" : "codex.row.listed")
        case let .unknown(command):
            let shown = oneLine(CodexShellCommand.displayed(command))
            switch (phase, shown.isEmpty) {
            case (.running, false): return words("codex.row.running", shown)
            case (.running, true): return words("codex.row.runningCommand")
            case (.stopped, false): return words("codex.row.stopped", shown)
            case (.stopped, true): return words("codex.row.stoppedCommand")
            case (_, false): return words("codex.row.ran", shown)
            case (_, true): return words("codex.row.ranCommand")
            }
        }
    }

    static func codexPath(_ path: String) -> String {
        var text = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("./") { text.removeFirst(2) }
        return text.replacingOccurrences(of: "\\", with: "/")
    }

    private static func claudeShell(
        _ command: ConversationCommand,
        phase: ConversationItemPhase,
        localize: Localize
    ) -> ConversationLineWords {
        if let description = command.description,
           let described = claudeDescribed(description, phase: phase, failedVerb: "claude.bash.failed",
                                           localize: localize) {
            return described
        }
        let shown = oneLine(firstLine(command.command))
        return ConversationLineWords(verb: localize("claude.bash.\(claudeState(phase))"),
                                     trailing: shown.isEmpty ? localize("claude.bash.aCommand") : shown)
    }

    private static func claudeDescribed(
        _ description: String,
        phase: ConversationItemPhase,
        failedVerb: String,
        localize: Localize
    ) -> ConversationLineWords? {
        let description = oneLine(description)
        guard !description.isEmpty else { return nil }
        let forms = ClaudeDescriptionVerbs.forms(of: description)
        switch phase {
        case .running: return ConversationLineWords(verb: "", trailing: forms?.running ?? description)
        case .completed: return ConversationLineWords(verb: "", trailing: forms?.done ?? description)
        case .stopped: return ConversationLineWords(verb: "", trailing: description)
        case .failed:
            if let forms {
                let words = localize("claude.failedTo")
                return ConversationLineWords.filling(words, [words.hasPrefix("%@") ? description : forms.infinitive])
            }
            return ConversationLineWords(verb: localize(failedVerb), trailing: description)
        }
    }

    private static func markingStop(
        _ words: ConversationLineWords, phase: ConversationItemPhase, localize: Localize
    ) -> ConversationLineWords {
        guard phase == .stopped else { return words }
        return ConversationLineWords(leading: words.text, verb: localize("Stopped"))
    }

    private static func claudeState(_ phase: ConversationItemPhase) -> String {
        switch phase {
        case .running: "running"
        case .failed: "failed"
        case .completed, .stopped: "done"
        }
    }

    private static func plainCommandVerb(_ phase: ConversationItemPhase, localize: Localize) -> String {
        switch phase {
        case .running: localize("Running")
        case .completed: localize("Ran")
        case .failed: localize("Failed to run")
        case .stopped: localize("Stopped")
        }
    }

    static func tool(
        _ tool: ConversationTool,
        phase: ConversationItemPhase,
        harness: HarnessKind,
        workspaceURL: URL?,
        localize: Localize = { L10n.string($0) }
    ) -> ConversationLineWords {
        if harness == .claudeCode, let words = claudeTool(tool, phase: phase, localize: localize) {
            return words
        }
        if case let .worded(lines) = tool.kind { return lines.first ?? ConversationLineWords(verb: "") }
        let verb = tool.kind.label
        if case let .activity(kind) = tool.kind {
            if let label = activityMCPLabel(kind: kind, name: tool.name, input: tool.input) {
                if phase == .failed { return ConversationLineWords(verb: "", trailing: label) }
                return markingStop(
                    ConversationLineWords.filling(localize(phase == .running ? "claude.using" : "claude.used"), [label]),
                    phase: phase, localize: localize
                )
            }
            if ACPEventProjector.isUpdateStepsByTitle(tool.name),
               kind.isEmpty || kind.lowercased() == "other" {
                return markingStop(
                    ConversationLineWords(verb: localize("claude.todos.\(claudeState(phase))")),
                    phase: phase, localize: localize
                )
            }
            if let words = titleSaying(kind, tool.name) { return words }
        }
        let subject = tool.name.isEmpty || tool.name == verb ? "" : relative(tool.name, to: workspaceURL)
        switch tool.kind {
        case .imageView where phase == .failed, .imageGeneration where phase == .failed:
            return ConversationLineWords(verb: verb, trailing: subject)
        case .imageView:
            if subject.isEmpty { return ConversationLineWords(verb: localize("codex.row.viewedAnImage")) }
            return .filling(localize(phase == .running ? "codex.row.viewingImage" : "codex.row.viewedImage"), [subject])
        case .imageGeneration:
            if phase == .running { return ConversationLineWords(verb: localize("codex.row.generatingImage")) }
            return ConversationLineWords(verb: localize("codex.row.generatedImage"), trailing: subject)
        default:
            let words = ConversationLineWords(verb: verb, trailing: subject)
            return NewDesign.isOn ? markingStop(words, phase: phase, localize: localize) : words
        }
    }

    static func marksFailure(_ item: ConversationItem, harness: HarnessKind) -> Bool {
        guard item.phase == .failed else { return false }
        switch item.kind {
        case let .command(command):
            return harness == .codex && command.status.lowercased() != "declined"
        case let .fileChange(change):
            return change.rows.allSatisfy { $0.state != .rejected }
        case let .tool(tool):
            return !saysFailure(tool, phase: item.phase, harness: harness)
        default:
            return false
        }
    }

    static func spoken(_ words: [ConversationLineWords], marksFailure: Bool) -> String {
        (words.map(\.text) + (marksFailure ? [L10n.string("Failed")] : [])).joined(separator: ", ")
    }

    static func saysFailure(_ tool: ConversationTool, phase: ConversationItemPhase, harness: HarnessKind) -> Bool {
        guard phase == .failed else { return false }
        if harness == .claudeCode, case let .activity(name) = tool.kind { return claudeToolStem(name) != nil }
        if case let .activity(kind) = tool.kind,
           ACPEventProjector.isUpdateStepsByTitle(tool.name),
           kind.isEmpty || kind.lowercased() == "other" { return true }
        return false
    }

    private static func titleSaying(_ kind: String, _ title: String) -> ConversationLineWords? {
        let parts = title.split(separator: " ", maxSplits: 1)
        guard let first = parts.first, !kind.isEmpty else { return nil }
        var word = first.lowercased()
        while let last = word.last, last.isPunctuation || last == "`" { word.removeLast() }
        let base = kind.lowercased()
        let forms: Set<String> = base.hasSuffix("e")
            ? [base, base + "s", base.dropLast() + "ing", base + "d"]
            : [base, base + "s", base + "ing", base + "ed"]
        guard forms.contains(word) else { return nil }
        return ConversationLineWords(verb: String(first), trailing: parts.count > 1 ? String(parts[1]) : "")
    }

    private static func relative(_ subject: String, to workspaceURL: URL?) -> String {
        guard let workspaceURL else { return subject }
        let relative = PathRules.current.relativePath(of: subject, in: PathRules.current.path(of: workspaceURL.standardizedFileURL))
        return relative.flatMap { $0.isEmpty ? nil : $0 } ?? subject
    }

    static func claudeTool(
        _ tool: ConversationTool,
        phase: ConversationItemPhase,
        localize: Localize = { L10n.string($0) }
    ) -> ConversationLineWords? {
        claudeToolWords(tool, phase: phase, localize: localize).map { markingStop($0, phase: phase, localize: localize) }
    }

    private static func claudeToolWords(
        _ tool: ConversationTool,
        phase: ConversationItemPhase,
        localize: Localize
    ) -> ConversationLineWords? {
        guard case let .activity(name) = tool.kind else { return nil }
        let arguments = ClaudeToolArguments(tool: name, input: tool.input)
        func words(_ stem: String, _ target: String?) -> ConversationLineWords {
            ConversationLineWords(verb: localize("claude.\(stem).\(claudeState(phase))"),
                                  trailing: target.map(oneLine) ?? "")
        }
        guard let stem = claudeToolStem(name) else {
            let label = mcpLabel(name, account: arguments[ConnectorToolNaming.accountArgument]) ?? name
            if phase == .failed { return ConversationLineWords(verb: "", trailing: label) }
            return ConversationLineWords.filling(
                localize(phase == .running ? "claude.using" : "claude.used"), [label]
            )
        }
        switch stem {
        case "read", "write":
            return words(stem, arguments["file_path"].map(fileName))
        case "edit":
            return words(stem, arguments[name == "NotebookEdit" ? "notebook_path" : "file_path"].map(fileName))
        case "search":
            return words(stem, arguments["pattern"])
        case "list":
            return words(stem, arguments["path"])
        case "fetch":
            return words(stem, arguments["url"])
        case "webSearch":
            return words(stem, arguments["query"])
        case "agent":
            if let description = arguments["description"],
               let described = claudeDescribed(description, phase: phase, failedVerb: "claude.agent.failed",
                                               localize: localize) {
                return described
            }
            return words(stem, nil)
        case "skill":
            return words(stem, arguments["skill"].map { "/" + $0 })
        case "todos" where phase != .running && phase != .failed && arguments.isEmptyList("todos"):
            return ConversationLineWords(verb: localize("claude.todos.cleared"))
        default:
            return words(stem, nil)
        }
    }

    private static func claudeToolStem(_ name: String) -> String? {
        switch name {
        case "Read": "read"
        case "Write": "write"
        case "Edit", "MultiEdit", "NotebookEdit": "edit"
        case "Grep", "Glob": "search"
        case "LS": "list"
        case "WebFetch": "fetch"
        case "WebSearch": "webSearch"
        case "Task", "Agent": "agent"
        case "Skill": "skill"
        case "TodoWrite": "todos"
        default: nil
        }
    }

    static func toolAccessibilityLabel(_ tool: ConversationTool) -> String {
        if case let .activity(kind) = tool.kind,
           let label = activityMCPLabel(kind: kind, name: tool.name, input: tool.input) {
            return label
        }
        return tool.name.isEmpty ? tool.kind.label : tool.name
    }

    private static func activityMCPLabel(kind: String, name: String, input: String?) -> String? {
        if input?.contains("\"ServerName\"") == true,
           let call = AgentToolHarnessApproval.antigravityLazyCall(
               kind: kind, title: name, input: ConversationAgentRunProjection.arguments(in: input)) {
            return lazyCallLabel(call)
        }
        let account = ClaudeToolArguments(tool: "", input: input)[ConnectorToolNaming.accountArgument]
        let allowsBarePrefix = kind.isEmpty || kind.lowercased() == "other"
        let namesOtherServers = !acpKindsOtherThanMCP.contains(kind.lowercased())
        return mcpLabel(name, account: account, allowsBareServerPrefix: allowsBarePrefix,
                        allowsUnsplitServerName: namesOtherServers)
            ?? mcpLabel(kind, account: account)
    }

    static func lazyCallLabel(_ call: (tool: String, arguments: JSONValue?)) -> String? {
        mcpLabel("mcp__\(AgentToolEnvironment.serverName)__\(call.tool)",
                 account: call.arguments?[ConnectorToolNaming.accountArgument]?.stringValue)
    }

    private static let acpKindsOtherThanMCP: Set<String> = ["read", "edit", "execute", "search", "delete", "move", "fetch"]

    static func mcpLabel(_ name: String, account: String? = nil, allowsBareServerPrefix: Bool = false,
                         allowsUnsplitServerName: Bool = true) -> String? {
        if let toolName = ConnectorToolLabels.yardletToolName(fromHarnessTool: name,
                                                              allowsBareServerPrefix: allowsBareServerPrefix) {
            if let label = ConnectorToolLabels.shared.label(forTool: toolName) {
                return "\(label.connectorName(account: account)): \(ConnectorToolLabels.spaced(label.tool))"
            }
            return "\(AgentToolEnvironment.serverName): \(ConnectorToolLabels.spaced(toolName))"
        }
        let name = ConnectorToolLabels.harnessToolName(name)
        func spaced(_ text: String) -> String {
            text.replacingOccurrences(of: "_+", with: " ", options: .regularExpression)
        }
        if allowsUnsplitServerName, !name.hasPrefix("mcp__"), name.hasPrefix("mcp_"),
           name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }) {
            let parts = name.dropFirst(4).split(separator: "_")
            guard parts.count >= 2, parts.allSatisfy({ $0.contains(where: { $0.isLetter || $0.isNumber }) }) else {
                return nil
            }
            return spaced(parts.joined(separator: "_"))
        }
        guard name.hasPrefix("mcp__") else { return nil }
        var rest = String(name.dropFirst(5))
        while rest.hasSuffix("_") { rest.removeLast() }
        guard let split = rest.range(of: "__", options: .backwards), split.lowerBound > rest.startIndex else {
            return nil
        }
        let tool = String(rest[split.upperBound...])
        let server = String(rest[..<split.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        guard !tool.isEmpty, !server.isEmpty else { return nil }
        if UUID(uuidString: server) != nil { return spaced(tool) }
        return "\(spaced(server)): \(spaced(tool))"
    }

    static func fileName(_ path: String) -> String {
        var trimmed = path
        if trimmed.hasSuffix("/") || trimmed.hasSuffix("\\") { trimmed.removeLast() }
        guard let slash = trimmed.lastIndex(where: { $0 == "/" || $0 == "\\" }) else { return trimmed }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    static func oneLine(_ text: String) -> String {
        var line = ""
        var appended = 0
        var spaced = false
        for character in text {
            if character.isWhitespace || character.isNewline {
                spaced = !line.isEmpty
                continue
            }
            if spaced {
                line.append(" ")
                appended += 1
                spaced = false
            }
            line.append(character)
            appended += 1
            if appended > subjectLimit {
                appended = line.count
                if appended > subjectLimit { return String(line.prefix(subjectLimit)) + "…" }
            }
        }
        return line
    }

    static func firstLine(_ text: String) -> String {
        text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? text
    }
}

struct ClaudeToolArguments {
    private var values: [String: String] = [:]
    private var emptyLists: Set<String> = []
    private var text: (input: String, lead: String, leadText: String?)?

    init(tool: String, input: String?, lead leadText: String? = nil) {
        guard let input, !input.isEmpty else { return }
        if let object = Self.jsonObject(input), !object.isEmpty {
            for (key, value) in object {
                if let text = value.stringValue { values[key] = text }
                if case let .array(items) = value, items.isEmpty { emptyLists.insert(key) }
            }
            return
        }
        guard let fields = ClaudeEventProjector.toolInputFields[tool], let lead = fields.first else { return }
        if let leadText, !leadText.isEmpty, input.hasPrefix(leadText) {
            values[lead] = ConversationLineWording.firstLine(leadText)
            text = (input, lead, leadText)
        } else {
            let end = input.range(of: "\n\n")?.lowerBound ?? input.endIndex
            values[lead] = ConversationLineWording.firstLine(String(input[..<end]))
            text = (input, lead, nil)
        }
    }

    private static func trailingFields(of input: String, lead: String, leadText: String?) -> [String: String] {
        let blocks = if let leadText {
            String(input.dropFirst(leadText.count)).components(separatedBy: "\n\n").filter { !$0.isEmpty }
        } else {
            Array(input.components(separatedBy: "\n\n").dropFirst())
        }
        var values: [String: String] = [:]
        for block in blocks.reversed() {
            let lines = block.components(separatedBy: "\n")
            if let first = lines.first, first.hasSuffix(":"), lines.count > 1, Self.isFieldName(first.dropLast()) {
                let name = String(first.dropLast())
                if values[name] == nil, name != lead { values[name] = lines.dropFirst().joined(separator: "\n") }
                continue
            }
            let named = lines.compactMap { line -> (String, String)? in
                guard let colon = line.range(of: ": "), Self.isFieldName(line[..<colon.lowerBound]) else { return nil }
                return (String(line[..<colon.lowerBound]), String(line[colon.upperBound...]))
            }
            guard named.count == lines.count else { break }
            for (name, value) in named where values[name] == nil && name != lead { values[name] = value }
        }
        return values
    }

    private static func isFieldName(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "_") }
    }

    subscript(_ name: String) -> String? {
        if let value = values[name] { return value }
        guard let text, name != text.lead else { return nil }
        return Self.trailingFields(of: text.input, lead: text.lead, leadText: text.leadText)[name]
    }

    func isEmptyList(_ name: String) -> Bool { emptyLists.contains(name) }

    private static func jsonObject(_ text: String) -> [String: JSONValue]? {
        guard text.first == "{" else { return nil }
        let keeps = text.utf8.count <= ParsedInputs.longestKept
        if keeps, let kept = parsed.object(for: text) { return kept.object }
        guard let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            if keeps { parsed.keep(nil, for: text) }
            return nil
        }
        if keeps { parsed.keep(value.objectValue, for: text) }
        return value.objectValue
    }

    private final class ParsedInputs: @unchecked Sendable {
        struct Entry { let object: [String: JSONValue]? }
        static let longestKept = 4_096
        private let lock = NSLock()
        private var entries: [String: Entry] = [:]
        private let limit = 2_048

        func object(for text: String) -> Entry? { lock.withLock { entries[text] } }

        func keep(_ object: [String: JSONValue]?, for text: String) {
            lock.withLock {
                if entries.count >= limit { entries.removeAll(keepingCapacity: true) }
                entries[text] = Entry(object: object)
            }
        }
    }

    private static let parsed = ParsedInputs()
}

extension CodexNoticeItem {
    var displayMessage: String {
        switch kind {
        case .modelRerouted: L10n.format("Your request was routed to %@.", message)
        case .warning, .configWarning, .deprecationNotice: message
        }
    }
}

extension ConversationTool.Kind {
    var wordedLines: [ConversationLineWords]? {
        if case let .worded(lines) = self { return lines }
        return nil
    }

    var label: String {
        switch self {
        case let .activity(kind): kind
        case .mcp: L10n.string("MCP tool")
        case .dynamic: L10n.string("Tool call")
        case .webSearch: L10n.string("Web search")
        case .imageView, .imageGeneration: L10n.string("Image")
        case .sleep: L10n.string("Sleep")
        case .review: L10n.string("Review")
        case .hook: L10n.string("Hook")
        case let .unknown(type): type ?? L10n.string("Unknown item")
        case let .worded(lines): lines.map(\.text).joined(separator: ", ")
        }
    }
}
