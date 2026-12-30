import Foundation
import YardletRemote

extension TranscriptMarkdownDialect {
    init(messagesOf harness: HarnessKind) {
        self = harness == .codex ? .codex : .standard
    }

    func copyText(_ text: String) -> String {
        self == .codex ? CodexMessageDirectives.copyText(text) : text
    }
}

struct CodexDirectiveSyntax: Equatable, Sendable {
    let name: String
    let label: String?
    let attributes: [String: String]
    let end: String.Index

    static func read(_ text: String, from start: String.Index) -> Self? {
        var index = start
        guard index < text.endIndex, text[index].isASCII, text[index].isLetter else { return nil }
        while index < text.endIndex, isNameCharacter(text[index]) { index = text.index(after: index) }
        let name = String(text[start..<index])
        var label: String?
        if index < text.endIndex, text[index] == "[" {
            var cursor = text.index(after: index)
            var value = ""
            var closed = false
            while cursor < text.endIndex {
                let character = text[cursor]
                if character == "\n" { break }
                if character == "\\", text.index(after: cursor) < text.endIndex {
                    value.append(character)
                    cursor = text.index(after: cursor)
                    value.append(text[cursor])
                } else if character == "]" {
                    closed = true
                    break
                } else {
                    value.append(character)
                }
                cursor = text.index(after: cursor)
            }
            guard closed else { return nil }
            label = value
            index = text.index(after: cursor)
        }
        var attributes: [String: String] = [:]
        if index < text.endIndex, text[index] == "{" {
            guard let (parsed, close) = readAttributes(text, from: text.index(after: index)) else { return nil }
            attributes = parsed
            index = text.index(after: close)
        } else if label == nil {
            return nil
        }
        return Self(name: name, label: label, attributes: attributes, end: index)
    }

    private static func readAttributes(_ text: String, from start: String.Index) -> ([String: String], String.Index)? {
        var attributes: [String: String] = [:]
        var index = start
        func skipSpaces() { while index < text.endIndex, text[index] == " " || text[index] == "\t" { index = text.index(after: index) } }
        while true {
            skipSpaces()
            guard index < text.endIndex, text[index] != "\n" else { return nil }
            if text[index] == "}" { return (attributes, index) }
            var key = ""
            if text[index] == "#" || text[index] == "." {
                key = text[index] == "#" ? "id" : "class"
                index = text.index(after: index)
                var value = ""
                while index < text.endIndex, !" \t\n}".contains(text[index]) { value.append(text[index]); index = text.index(after: index) }
                attributes[key] = value
                continue
            }
            while index < text.endIndex, !" \t\n=}".contains(text[index]) { key.append(text[index]); index = text.index(after: index) }
            guard !key.isEmpty else { return nil }
            guard index < text.endIndex, text[index] == "=" else {
                attributes[key] = "true"
                continue
            }
            index = text.index(after: index)
            guard index < text.endIndex else { return nil }
            var value = ""
            if text[index] == "\"" || text[index] == "'" {
                let quote = text[index]
                index = text.index(after: index)
                var closed = false
                while index < text.endIndex {
                    let character = text[index]
                    if character == "\n" { break }
                    let next = text.index(after: index)
                    if character == "\\", next < text.endIndex, text[next] == quote || text[next] == "\\" {
                        index = next
                        value.append(text[index])
                    } else if character == quote {
                        closed = true
                        index = text.index(after: index)
                        break
                    } else {
                        value.append(character)
                    }
                    index = text.index(after: index)
                }
                guard closed else { return nil }
            } else {
                while index < text.endIndex, !" \t\n}".contains(text[index]) { value.append(text[index]); index = text.index(after: index) }
            }
            attributes[key] = value
        }
    }

    static func lines(_ text: String) -> [String] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    static func isNameCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
    }

    static func wholeLine(_ line: String, colons: Int) -> Self? {
        let indent = line.prefix { $0 == " " }
        guard indent.count <= 3 else { return nil }
        let marker = String(repeating: ":", count: colons)
        let body = line.dropFirst(indent.count)
        guard body.hasPrefix(marker), !body.dropFirst(colons).hasPrefix(":") else { return nil }
        guard let directive = read(line, from: body.index(body.startIndex, offsetBy: colons)),
              line[directive.end...].allSatisfy(\.isWhitespace) else { return nil }
        return directive
    }

    static func isContainerClose(_ line: String) -> Bool {
        let body = line.drop { $0 == " " }
        guard line.count - body.count <= 3 else { return false }
        let colons = body.prefix { $0 == ":" }
        return colons.count >= 3 && body.dropFirst(colons.count).allSatisfy(\.isWhitespace)
    }

    static func opensContainer(_ line: String) -> Bool {
        let body = line.drop { $0 == " " }
        guard line.count - body.count <= 3, body.hasPrefix(":::") else { return false }
        let rest = body.drop { $0 == ":" }
        return rest.first.map { $0.isASCII && $0.isLetter } ?? false
    }
}

struct CodexFileCitation: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case file
        case web(URL)
        case artifactSession
    }

    let path: String
    let target: Target
    let label: String?
    let lineStart: Int?
    let lineEnd: Int?
    let documentLocation: String?

    init?(attributes: [String: String]) {
        guard let path = attributes["path"]?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            return nil
        }
        let label = Self.text(attributes["label"]) ?? Self.text(attributes["title"])
        let isWeb = path.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil
        if attributes["mode"] == "live" {
            guard !isWeb, ["workbook", "presentation"].contains(attributes["artifact_kind"]) else { return nil }
            target = .artifactSession
        } else if isWeb {
            guard let url = URL(string: path) else { return nil }
            target = .web(url)
        } else {
            target = .file
        }
        self.path = path
        self.label = label
        lineStart = Self.positive(attributes["line_range_start"] ?? attributes["lineRangeStart"])
        lineEnd = Self.positive(attributes["line_range_end"] ?? attributes["lineRangeEnd"])
        documentLocation = Self.documentLocation(attributes, label: label)
    }

    init?(bracketPath: String, lineStart: Int, lineEnd: Int?) {
        let hasPrefix = bracketPath.hasPrefix("F:")
        let raw = (hasPrefix ? String(bracketPath.dropFirst(2)) : bracketPath).trimmingCharacters(in: .whitespaces)
        let path = raw.removingPercentEncoding ?? raw
        guard !path.isEmpty, hasPrefix || PathRules.current.isAbsolute(path) else { return nil }
        self.path = path
        target = .file
        label = nil
        self.lineStart = lineStart > 0 ? lineStart : nil
        self.lineEnd = lineEnd.flatMap { $0 > 0 ? $0 : nil }
        documentLocation = nil
    }

    var displayLabel: String {
        switch target {
        case .web: return label ?? path
        case .artifactSession: return label ?? path
        case .file: break
        }
        let fileName = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        guard let location = documentLocation ?? lineLabel else { return fileName }
        return "\(fileName) (\(location))"
    }

    private var lineLabel: String? {
        guard let lineStart else { return nil }
        if let lineEnd, lineEnd != lineStart { return L10n.format("lines %lld-%lld", lineStart, lineEnd) }
        if lineStart == 1, !Self.isCode(path) { return nil }
        return L10n.format("line %lld", lineStart)
    }

    var destination: String? {
        switch target {
        case let .web(url): return Self.encoded(url.absoluteString, keeping: Self.urlCharacters)
        case .artifactSession: return nil
        case .file:
            var fragment = ""
            if let lineStart {
                fragment = "#L\(lineStart)"
                if let lineEnd, lineEnd != lineStart { fragment += "-L\(lineEnd)" }
            }
            return Self.encoded(path, keeping: Self.pathCharacters) + fragment
        }
    }

    var markdown: String {
        let text = CodexMessageDirectives.escaped(displayLabel)
        guard let destination else { return text }
        return "[\(text)](\(destination))"
    }

    var copyText: String {
        guard let lineStart else { return path }
        if let lineEnd, lineEnd != lineStart { return "\(path):\(lineStart)-\(lineEnd)" }
        return lineStart == 1 ? path : "\(path):\(lineStart)"
    }

    private static func text(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func positive(_ value: String?) -> Int? {
        guard let value, let number = Int(value.trimmingCharacters(in: .whitespaces)), number > 0 else { return nil }
        return number
    }

    private static func documentLocation(_ attributes: [String: String], label: String?) -> String? {
        switch attributes["artifact_kind"]?.trimmingCharacters(in: .whitespaces) {
        case "document":
            return positive(attributes["page_number"]).map { L10n.format("page %lld", $0) }
        case "presentation":
            guard let slide = positive(attributes["slide_number"]) else { return nil }
            let slideLabel = L10n.format("slide %lld", slide)
            guard text(attributes["object_id"]) != nil, let label else { return slideLabel }
            return "\(slideLabel), \(label)"
        case "workbook":
            guard let sheet = text(attributes["sheet"]) else { return nil }
            if text(attributes["object_id"]) != nil {
                return label.map { "\(sheet), \($0)" }
            }
            return text(attributes["range"]).map { "\(sheet)!\($0)" }
        default:
            return nil
        }
    }

    private static func isCode(_ path: String) -> Bool {
        let name = (path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path).lowercased()
        if codeNames.contains(name) { return true }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return codeExtensions.contains(String(name[name.index(after: dot)...]))
    }

    private static let codeNames: Set<String> = [
        ".env", ".env.example", ".env.local", ".gitignore", ".npmrc", ".prettierignore", ".prettierrc", "cargo.lock",
        "cargo.toml", "dockerfile", "makefile", "package-lock.json", "package.json", "requirements.txt",
        "tsconfig.json", "yarn.lock"
    ]
    private static let codeExtensions: Set<String> = [
        "bash", "c", "cc", "cfg", "conf", "cpp", "css", "cxx", "go", "h", "har", "hh", "hpp", "htm", "html", "hxx",
        "ini", "ipynb", "java", "js", "json", "json5", "jsonl", "jsx", "less", "lock", "m", "mjs", "mts", "php",
        "phtml", "ps1", "py", "pyi", "rb", "rs", "sass", "scss", "sh", "sql", "toml", "ts", "tsx", "vue",
        "webmanifest", "xhtml", "xml", "yaml", "yml", "zsh"
    ]

    private static let pathCharacters = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/!$&'*+,;=:@")
    private static let urlCharacters = pathCharacters.union(CharacterSet(charactersIn: "?#%"))

    private static func encoded(_ text: String, keeping allowed: CharacterSet) -> String {
        text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}

struct CodexReviewComment: Equatable, Sendable {
    let title: String
    let priority: String?
    let body: String
    let file: String
    let startLine: Int
    let endLine: Int

    init?(attributes: [String: String]) {
        func text(_ key: String) -> String? {
            let value = attributes[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? nil : value
        }
        func integer(_ key: String) -> Int? {
            guard let value = text(key), let number = Double(value), number.isFinite else { return nil }
            return Int(exactly: number.rounded(.towardZero))
        }
        guard let title = text("title"), let body = text("body"), let file = text("file") else { return nil }
        let start = max(1, integer("start") ?? 1)
        let end = max(1, integer("end") ?? start)
        startLine = start
        endLine = max(start, end)
        self.body = body
        self.file = file
        let marked = integer("priority").map { priority in
            Self.mark(in: title) == nil ? "[P\(priority)] \(title)" : title
        } ?? title
        if let (priority, rest) = Self.mark(in: marked) {
            self.priority = priority
            self.title = rest
        } else {
            priority = nil
            self.title = marked
        }
    }

    func location(relativeTo workspace: URL?) -> String {
        let lines = startLine == endLine ? "\(endLine)" : "\(startLine)-\(endLine)"
        return "\(Self.displayPath(file, workspace: workspace)):\(lines)"
    }

    func link(relativeTo workspace: URL?) -> URL? {
        let url: URL
        if PathRules.current.isAbsolute(file) {
            url = URL(filePath: file)
        } else if let workspace {
            url = workspace.appending(path: Self.pathInWorkspace(file, workspace: workspace))
        } else {
            return nil
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = startLine == endLine ? "L\(startLine)" : "L\(startLine)-L\(endLine)"
        return components?.url
    }

    private static func mark(in title: String) -> (String, String)? {
        guard let match = title.firstMatch(of: /^(?:<sub>\s*)*\[([pP]\d)\](?:\s*<\/sub>)*\s*(.*)$/) else { return nil }
        return (String(match.1).uppercased(), String(match.2).trimmingCharacters(in: .whitespaces))
    }

    private static func displayPath(_ file: String, workspace: URL?) -> String {
        guard let workspace else { return file }
        if PathRules.current.isAbsolute(file) {
            let relative = PathRules.current.relativePath(of: file, in: PathRules.current.path(of: workspace.standardizedFileURL))
            return relative.flatMap { $0.isEmpty ? nil : $0 } ?? file
        }
        return pathInWorkspace(file, workspace: workspace)
    }

    private static func pathInWorkspace(_ file: String, workspace: URL) -> String {
        let folder = workspace.standardizedFileURL.lastPathComponent
        let components = file.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1, components.first.map(String.init) == folder else { return file }
        return components.dropFirst().joined(separator: "/")
    }
}

struct CodexSuggestedTask: Equatable, Sendable {
    let title: String
    let prompt: String
}

struct CodexVisualization: Equatable, Sendable {
    let title: String
    let file: String
    var isWide = false

    init(title: String, file: String, isWide: Bool = false) {
        self.title = title
        self.file = file
        self.isWide = isWide
    }

    static func title(_ title: String?, file: String) -> String {
        let written = title?.trimmingCharacters(in: .whitespaces) ?? ""
        if !written.isEmpty { return written }
        let name = PathRules.current.names(file).last { !$0.isEmpty } ?? file
        return name.hasSuffix(".html") ? String(name.dropLast(5)) : name
    }

    init?(referenceLine line: String) {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(Self.referenceStart), text.hasSuffix(Self.referenceEnd) {
            text = String(text.dropFirst().dropLast())
            guard text.hasPrefix("visualize" + Self.referenceMiddle) else { return nil }
            text = String(text.dropFirst("visualize".count + 1))
        } else {
            guard text.hasPrefix("visualize{"), text.hasSuffix("}") else { return nil }
            text = String(text.dropFirst("visualize".count))
        }
        guard let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let path = object["path"] as? String, path.lowercased().hasSuffix(".html") else { return nil }
        self.init(title: Self.title(object["title"] as? String, file: path), file: path,
                  isWide: object["mode"] as? String == "wide" || object["wide"] as? Bool == true)
    }

    static let referenceStart = "\u{E200}"
    static let referenceMiddle = "\u{E202}"
    static let referenceEnd = "\u{E201}"

    static func separatingReferences(_ text: String) -> String {
        guard text.contains(referenceStart) else { return text }
        var result = ""
        var rest = Substring(text)
        while let start = rest.range(of: referenceStart), let end = rest[start.upperBound...].range(of: referenceEnd) {
            let before = rest[..<start.lowerBound]
            result += before
            if before.last?.isNewline == false { result += "\n" }
            result += rest[start.lowerBound..<end.upperBound]
            rest = rest[end.upperBound...]
            if rest.first?.isNewline == false { result += "\n" }
        }
        return result + rest
    }
}

enum CodexMessageBlock: Equatable, Sendable {
    case markdown(String)
    case suggestedTask(CodexSuggestedTask)
    case details(summary: String, isOpen: Bool, body: String)
    case reviewComments([CodexReviewComment])
    case visualization(CodexVisualization)
    case questions([CodexUserQuestion])
}

enum CodexMessageDirectives {
    static let fileCitation = "codex-file-citation"
    static let followUp = "codex-followup"
    static let codeComment = "code-comment"
    static let suggestedTask = "task-stub"
    static let details = "github-details"
    static let inlineVisualization = "codex-inline-vis"
    static let liveVisualization = "codex-live-vis"
    static let question = "question_for_user"

    static let lineNames: Set<String> = [codeComment, suggestedTask, details, inlineVisualization]
    static let containerNames: Set<String> = [suggestedTask, details, question]
    static let inlineNames: Set<String> = [fileCitation, followUp]

    static func mayHoldDirectives(_ text: String) -> Bool {
        text.contains(":") && (text.contains("::") || text.contains(":codex-")) || text.contains("【")
            || text.contains(CodexVisualization.referenceStart) || text.contains("visualize{")
    }

    static func blocks(_ text: String) -> [CodexMessageBlock] {
        locatedBlocks(text).map(\.block)
    }

    static func locatedBlocks(_ text: String) -> [(block: CodexMessageBlock, line: Int)] {
        guard mayHoldDirectives(text) else { return [(.markdown(text), 0)] }
        let lines = CodexDirectiveSyntax.lines(CodexVisualization.separatingReferences(text))
        var blocks: [(block: CodexMessageBlock, line: Int)] = []
        var index = 0
        var pending: [String] = []
        var fence: Fence?
        func flush() {
            guard !pending.isEmpty else { return }
            let first = index - pending.count
            let markdown = pending.joined(separator: "\n")
            pending = []
            guard !markdown.allSatisfy(\.isWhitespace) else { return }
            blocks.append((.markdown(inlineMarkdown(markdown)), first))
        }
        while index < lines.count {
            let line = lines[index]
            if let open = fence {
                if open.closes(line) { fence = nil }
                pending.append(line)
                index += 1
                continue
            }
            if let opened = Fence(opening: line) {
                fence = opened
                pending.append(line)
                index += 1
                continue
            }
            if let directive = CodexDirectiveSyntax.wholeLine(line, colons: 3), containerNames.contains(directive.name),
               let close = containerClose(after: index, in: lines) {
                let body = lines[(index + 1)..<close].joined(separator: "\n")
                if directive.name == question {
                    let asked = CodexUserQuestion(body: body, attributes: directive.attributes).map { [$0] } ?? []
                    let between = pending.allSatisfy { $0.allSatisfy(\.isWhitespace) }
                    flush()
                    if between, case let .questions(earlier)? = blocks.last?.block {
                        blocks[blocks.count - 1].block = .questions(earlier + asked)
                    } else if !asked.isEmpty {
                        blocks.append((.questions(asked), index))
                    }
                    index = close + 1
                    continue
                }
                flush()
                blocks.append((container(directive, body: body), index + 1))
                index = close + 1
                continue
            }
            if let visualization = CodexVisualization(referenceLine: line) {
                flush()
                blocks.append((.visualization(visualization), index))
                index += 1
                continue
            }
            if let directive = CodexDirectiveSyntax.wholeLine(line, colons: 2), lineNames.contains(directive.name) {
                if directive.name == codeComment {
                    flush()
                    let comment = CodexReviewComment(attributes: directive.attributes)
                    if case let .reviewComments(comments)? = blocks.last?.block {
                        blocks[blocks.count - 1].block = .reviewComments(comments + (comment.map { [$0] } ?? []))
                    } else {
                        blocks.append((.reviewComments(comment.map { [$0] } ?? []), index))
                    }
                } else if let block = leaf(directive) {
                    flush()
                    blocks.append((block, index))
                } else {
                    pending.append(line)
                }
                index += 1
                continue
            }
            pending.append(line)
            index += 1
        }
        flush()
        blocks.removeAll { entry in
            if case let .reviewComments(comments) = entry.block { return comments.isEmpty }
            return false
        }
        guard text.contains(Character("\r")) else { return blocks }
        var lineNumber = 0
        let offsets = lines.map { line in
            let start = lineNumber
            let content = line.dropLast(line.last == "\r" ? 1 : 0)
            lineNumber += 1 + content.utf8.count(where: { $0 == 13 })
            return start
        }
        return blocks.map { ($0.block, offsets[$0.line]) }
    }

    private static func containerClose(after index: Int, in lines: [String]) -> Int? {
        var depth = 1
        var fence: Fence?
        for position in (index + 1)..<lines.count {
            let line = lines[position]
            if let open = fence {
                if open.closes(line) { fence = nil }
                continue
            }
            if let opened = Fence(opening: line) {
                fence = opened
                continue
            }
            if CodexDirectiveSyntax.opensContainer(line) {
                depth += 1
            } else if CodexDirectiveSyntax.isContainerClose(line) {
                depth -= 1
                if depth == 0 { return position }
            }
        }
        return nil
    }

    private static func container(_ directive: CodexDirectiveSyntax, body: String) -> CodexMessageBlock {
        if directive.name == suggestedTask {
            return .suggestedTask(CodexSuggestedTask(title: directive.attributes["title"] ?? "", prompt: body))
        }
        return .details(summary: directive.attributes["summary"] ?? "", isOpen: directive.attributes["open"] == "true",
                        body: body)
    }

    private static func leaf(_ directive: CodexDirectiveSyntax) -> CodexMessageBlock? {
        switch directive.name {
        case suggestedTask:
            return .suggestedTask(CodexSuggestedTask(title: directive.attributes["title"] ?? "",
                                                     prompt: directive.label ?? ""))
        case details:
            return .details(summary: directive.attributes["summary"] ?? "", isOpen: directive.attributes["open"] == "true",
                            body: directive.label ?? "")
        case inlineVisualization:
            guard let file = directive.attributes["path"] ?? directive.attributes["file"],
                  !file.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return .visualization(CodexVisualization(
                title: CodexVisualization.title(directive.attributes["title"], file: file), file: file,
                isWide: directive.attributes["mode"] == "wide" || directive.attributes["wide"] == "true"))
        default:
            return nil
        }
    }

    static func inlineMarkdown(_ text: String) -> String {
        rewritingInline(text) { kind in
            switch kind {
            case let .citation(citation): citation?.markdown ?? ""
            case let .bracketCitation(citation): citation.markdown
            case let .followUp(phrase): phrase
            }
        }
    }

    static func copyText(_ text: String) -> String {
        guard mayHoldDirectives(text) else { return text }
        var lines: [String] = []
        var fence: Fence?
        let source = CodexDirectiveSyntax.lines(CodexVisualization.separatingReferences(text))
        var index = 0
        while index < source.count {
            let line = source[index]
            index += 1
            if let open = fence {
                if open.closes(line) { fence = nil }
                lines.append(line)
                continue
            }
            if let opened = Fence(opening: line) {
                fence = opened
                lines.append(line)
                continue
            }
            if let directive = CodexDirectiveSyntax.wholeLine(line, colons: 3), directive.name == question,
               let close = containerClose(after: index - 1, in: source) {
                let body = source[index..<close].joined(separator: "\n")
                if let asked = CodexUserQuestion(body: body, attributes: directive.attributes) {
                    lines.append(asked.copyText)
                }
                index = close + 1
                continue
            }
            if CodexVisualization(referenceLine: line) != nil { continue }
            if let directive = CodexDirectiveSyntax.wholeLine(line, colons: 2),
               directive.name == inlineVisualization || directive.name == liveVisualization {
                continue
            }
            lines.append(line)
        }
        return rewritingInline(lines.joined(separator: "\n"), keepingCitations: true) { kind in
            switch kind {
            case let .bracketCitation(citation): citation.copyText
            case let .followUp(phrase): phrase
            case .citation: ""
            }
        }
    }

    enum InlineDirective {
        case citation(CodexFileCitation?)
        case bracketCitation(CodexFileCitation)
        case followUp(String)
    }

    private static func rewritingInline(
        _ text: String, keepingCitations: Bool = false, _ replacement: (InlineDirective) -> String
    ) -> String {
        guard text.contains(":codex-") || text.contains("【") else { return text }
        var result = ""
        var fence: Fence?
        let lines = CodexDirectiveSyntax.lines(text)
        for (number, line) in lines.enumerated() {
            if number > 0 { result += "\n" }
            if let open = fence {
                if open.closes(line) { fence = nil }
                result += line
                continue
            }
            if let opened = Fence(opening: line) {
                fence = opened
                result += line
                continue
            }
            result += rewritingLine(line, keepingCitations: keepingCitations, replacement)
        }
        return result
    }

    private static func rewritingLine(
        _ line: String, keepingCitations: Bool, _ replacement: (InlineDirective) -> String
    ) -> String {
        var result = ""
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == "`" {
                let run = line[index...].prefix { $0 == "`" }
                let after = run.endIndex
                if let close = line[after...].range(of: String(run)),
                   close.upperBound == line.endIndex || line[close.upperBound] != "`" {
                    result += line[index..<close.upperBound]
                    index = close.upperBound
                } else {
                    result += run
                    index = after
                }
                continue
            }
            if character == "\\", line.index(after: index) < line.endIndex {
                result += line[index...line.index(after: index)]
                index = line.index(index, offsetBy: 2)
                continue
            }
            if character == ":", index == line.startIndex || line[line.index(before: index)] != ":",
               let directive = CodexDirectiveSyntax.read(line, from: line.index(after: index)),
               inlineNames.contains(directive.name) {
                if directive.name == fileCitation {
                    if keepingCitations {
                        result += line[index..<directive.end]
                    } else {
                        result += replacement(.citation(CodexFileCitation(attributes: directive.attributes)))
                    }
                } else {
                    result += replacement(.followUp(directive.label ?? ""))
                }
                index = directive.end
                continue
            }
            if character == "【", let (citation, end) = bracketCitation(in: line, at: index) {
                result += replacement(.bracketCitation(citation))
                index = end
                continue
            }
            result.append(character)
            index = line.index(after: index)
        }
        return result
    }

    private static func bracketCitation(in line: String, at start: String.Index) -> (CodexFileCitation, String.Index)? {
        let rest = line[line.index(after: start)...]
        guard let dagger = rest.range(of: "†L"), let close = rest[dagger.upperBound...].firstIndex(of: "】") else {
            return nil
        }
        let path = String(rest[..<dagger.lowerBound]).trimmingCharacters(in: .whitespaces)
        let range = rest[dagger.upperBound..<close]
        guard let match = range.wholeMatch(of: /(\d+)(?:-L(\d+))?/), let lineStart = Int(match.1),
              let citation = CodexFileCitation(bracketPath: path, lineStart: lineStart,
                                               lineEnd: match.2.flatMap { Int($0) }) else { return nil }
        return (citation, line.index(after: close))
    }

    static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if character.isASCII, character.isPunctuation || character.isSymbol { result.append("\\") }
            result.append(character)
        }
        return result
    }

    struct Fence {
        let marker: Character
        let length: Int

        init?(opening line: String) {
            let indent = line.prefix { $0 == " " }
            guard indent.count <= 3 else { return nil }
            let body = line.dropFirst(indent.count)
            guard let first = body.first, first == "`" || first == "~" else { return nil }
            let run = body.prefix { $0 == first }
            guard run.count >= 3, first == "~" || !body.dropFirst(run.count).contains("`") else { return nil }
            marker = first
            length = run.count
        }

        func closes(_ line: String) -> Bool {
            let indent = line.prefix { $0 == " " }
            guard indent.count <= 3 else { return false }
            let body = line.dropFirst(indent.count)
            let run = body.prefix { $0 == marker }
            return run.count >= length && body.dropFirst(run.count).allSatisfy(\.isWhitespace)
        }
    }
}
