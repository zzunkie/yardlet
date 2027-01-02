import Foundation

public struct MobileHandoffRecord: Equatable, Sendable {
    public enum Heading: String, Equatable, Sendable, CaseIterable {
        case firstRequest
        case yourMessages
        case recentConversation
        case changedFiles
        case noteToAI
    }

    public enum Style: String, Equatable, Sendable {
        case words
        case reply
        case quote
        case note
    }

    public enum Speaker: Equatable, Sendable {
        case you
        case ai
        case plan
        case from(String)
        case anotherTask
        case scheduledTask
    }

    public enum Note: Equatable, Sendable {
        case nothing
        case firstRequestLeftOut
        case replyBeginningLeftOut
        case olderMessagesLeftOut(Int)
        case olderRepliesLeftOut(Int)
        case olderFilesLeftOut(Int)
    }

    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: Int
        public var style: Style
        public var speaker: Speaker?
        public var text: String
        public var note: Note?
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public let id: Int
        public var heading: Heading?
        public var entries: [Entry]
    }

    public private(set) var sections: [Section] = []

    public init(_ text: String) {
        let body = Self.envelopeBodies(text) ?? text
        for part in Self.parts(of: body) {
            let pieces = Self.entries(of: part)
            guard !pieces.isEmpty else { continue }
            sections.append(Section(id: sections.count, heading: part.heading, entries: pieces.enumerated().map {
                Entry(id: $0, style: $1.style, speaker: $1.speaker, text: $1.text, note: $1.note)
            }))
        }
    }

    typealias Piece = (style: Style, speaker: Speaker?, text: String, note: Note?)

    struct Part {
        var heading: Heading?
        var lines: [Substring]
    }

    static let titles: [(Heading, [String])] = [
        (.firstRequest, ["Initial Request"]),
        (.yourMessages, ["Person's Instructions and Decisions", "Intervening Instructions and Decisions"]),
        (.recentConversation, ["Recent Conversation", "Intervening Conversation"]),
        (.changedFiles, ["Changed Files"]),
        (.noteToAI, ["Local History Note"]),
    ]

    static let emptyBodies: Set<String> = [
        "(No initial user request recorded.)", "(No new instructions from the person.)",
        "(No additional instructions beyond the initial request.)", "(No direct person instructions recorded.)",
        "(No agent replies yet.)", "(None)",
    ]

    static func envelopeBodies(_ text: String) -> String? {
        let tag = "yardlet-context"
        let trimmed = text.drop { $0.isWhitespace || $0.isNewline }
        guard trimmed.hasPrefix("<\(tag) "), let headEnd = trimmed.firstIndex(of: ">"),
              let close = trimmed.range(of: "</\(tag)>", range: trimmed.index(after: headEnd)..<trimmed.endIndex) else { return nil }
        let head = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: tag.count + 2)..<headEnd])
        guard value("source", in: head) != nil else { return nil }
        let ids = (value("sections", in: head) ?? "").split(separator: ",").map(String.init)
        let inner = trimmed[trimmed.index(after: headEnd)..<close.lowerBound]
        var starts: [Range<Substring.Index>] = []
        var from = inner.startIndex
        for id in ids {
            guard let range = inner.range(of: "\n## [\(id)] ", range: from..<inner.endIndex) else { return nil }
            starts.append(range)
            from = range.upperBound
        }
        return starts.indices.map { index in
            let end = index + 1 < starts.count ? starts[index + 1].lowerBound : inner.endIndex
            let chunk = inner[starts[index].upperBound..<end]
            let title = chunk.prefix { $0 != "\n" }
            return chunk.dropFirst(title.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }.joined(separator: "\n\n")
    }

    private static func value(_ name: String, in head: String) -> String? {
        let spaced = " " + head
        guard let range = spaced.range(of: " \(name)=\"") else { return nil }
        let rest = spaced[range.upperBound...]
        guard let close = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<close])
    }

    static func parts(of body: String) -> [Part] {
        var parts = [Part(heading: nil, lines: [])]
        var next = 0
        var followsBlank = true
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if followsBlank, line.hasPrefix("## "), let found = titles.indices.dropFirst(next).first(where: {
                titles[$0].1.contains(String(line.dropFirst(3)))
            }) {
                parts.append(Part(heading: titles[found].0, lines: []))
                next = found + 1
            } else {
                parts[parts.count - 1].lines.append(line)
            }
            followsBlank = line.isEmpty
        }
        return parts
    }

    static func entries(of part: Part) -> [Piece] {
        switch part.heading {
        case .firstRequest: request(part.lines)
        case .yourMessages: instructions(part.lines)
        case .recentConversation: conversation(part.lines)
        case .changedFiles: files(part.lines)
        case .noteToAI, nil: pieces(.words, nil, part.lines, isEscaped: false)
        }
    }

    private static func request(_ lines: [Substring]) -> [Piece] {
        guard let first = lines.first, first.hasPrefix("[Delegated from "), first.hasSuffix("]") else {
            return pieces(.words, nil, lines)
        }
        return pieces(.words, sender(in: first) ?? .anotherTask, lines.dropFirst())
    }

    private static func instructions(_ lines: [Substring]) -> [Piece] {
        var last = 0
        let blocks = blocks(lines) { line in
            guard line.hasPrefix("[User #"), line.hasSuffix("]"),
                  let number = Int(line.dropFirst(7).prefix { $0.isNumber }), number > last else { return false }
            last = number
            return true
        }
        return blocks.flatMap { head, lines -> [Piece] in
            guard let head else { return pieces(.words, nil, lines) }
            guard lines.first == "> Preceding agent reply:" else { return pieces(.words, sender(in: head), lines) }
            let quoted = lines.dropFirst().prefix { $0.hasPrefix(">") }
            return pieces(.quote, .ai, quoted.map { $0.dropFirst($0.hasPrefix("> ") ? 2 : 1) }, isEscaped: false)
                + pieces(.words, .you, lines.dropFirst(1 + quoted.count))
        }
    }

    private static func conversation(_ lines: [Substring]) -> [Piece] {
        blocks(lines) { speaker($0) != nil }.flatMap { head, lines -> [Piece] in
            guard let (style, name) = head.flatMap(speaker) else { return pieces(.words, nil, lines) }
            return pieces(style, name, lines)
        }
    }

    private static func files(_ lines: [Substring]) -> [Piece] {
        let notes = lines.prefix { !$0.hasPrefix("- ") }
        return pieces(.words, nil, notes, isEscaped: false)
            + pieces(.words, nil, lines.dropFirst(notes.count).map { $0.hasPrefix("- ") ? $0.dropFirst(2) : $0 }, isEscaped: false)
    }

    private static func speaker(_ line: Substring) -> (Style, Speaker)? {
        guard line.hasPrefix("**"), line.hasSuffix(":**"), line.count > 5 else { return nil }
        let label = line.dropFirst(2).dropLast(3)
        switch label {
        case "User": return (.words, .you)
        case "Assistant": return (.reply, .ai)
        case "Assistant (Plan)": return (.reply, .plan)
        default: break
        }
        if label.hasPrefix("Scheduled Task") { return (.words, sender(in: label) ?? .scheduledTask) }
        let others = ["Delegated from ", "Task Message", "External Agent", "Task Notification"]
        guard others.contains(where: { label.hasPrefix($0) }) else { return nil }
        return (.words, sender(in: label) ?? .anotherTask)
    }

    private static func sender(in head: Substring) -> Speaker? {
        guard let open = head.firstIndex(of: "\""), let close = head.lastIndex(of: "\"") else { return nil }
        let name = open < close ? head[head.index(after: open)..<close] : ""
        return name.isEmpty ? nil : .from(String(name))
    }

    private static func blocks(_ lines: [Substring], isHead: (Substring) -> Bool) -> [(Substring?, ArraySlice<Substring>)] {
        var blocks: [(Substring?, ArraySlice<Substring>)] = []
        var head: Substring?
        var start = lines.startIndex
        for index in lines.indices where (index == lines.startIndex || lines[index - 1].isEmpty) && isHead(lines[index]) {
            blocks.append((head, lines[start..<index]))
            head = lines[index]
            start = index + 1
        }
        blocks.append((head, lines[start...]))
        return blocks
    }

    private static func pieces(_ style: Style, _ speaker: Speaker?, _ lines: some Collection<Substring>,
                               isEscaped: Bool = true) -> [Piece] {
        var rest = lines.drop { $0.isEmpty }
        var pieces: [Piece] = []
        if let note = rest.first.flatMap(note) {
            pieces.append((.note, speaker, "", note))
            rest = rest.dropFirst()
        }
        let text = rest.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !text.isEmpty {
            pieces.append((style, pieces.isEmpty ? speaker : nil, isEscaped ? unescaped(text) : text, nil))
        }
        return pieces
    }

    private static func note(_ line: Substring) -> Note? {
        if emptyBodies.contains(String(line)) { return .nothing }
        guard line.hasPrefix("["), line.hasSuffix("-token budget.]") || line.hasSuffix("its end follows.]") else { return nil }
        if line.hasPrefix("[Initial request omitted") { return .firstRequestLeftOut }
        if line.hasPrefix("[Beginning of this reply omitted") { return .replyBeginningLeftOut }
        guard let count = Int(line.drop { $0 != ":" }.dropFirst(2).prefix { $0.isNumber }) else { return nil }
        if line.hasPrefix("[Earlier person messages omitted: ") { return .olderMessagesLeftOut(count) }
        if line.hasPrefix("[Earlier agent replies omitted: ") { return .olderRepliesLeftOut(count) }
        if line.hasPrefix("[Earlier changed files omitted: ") { return .olderFilesLeftOut(count) }
        return nil
    }

    static func unescaped(_ text: String) -> String {
        var followsBlank = true, isFirst = true
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            guard !line.allSatisfy(\.isWhitespace) else {
                followsBlank = true
                return String(line)
            }
            defer { (followsBlank, isFirst) = (false, false) }
            guard followsBlank, line.hasPrefix("\\"), isStructure(line.drop { $0 == "\\" }, isFirst: isFirst) else {
                return String(line)
            }
            return String(line.dropFirst())
        }.joined(separator: "\n")
    }

    private static func isStructure(_ line: Substring, isFirst: Bool) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("## ") { return titles.contains { $0.1.contains(String(line.dropFirst(3))) } }
        if line.hasPrefix("**") { return line.hasSuffix(":**") }
        if line.hasPrefix("[") {
            return line.hasSuffix("]") && (line.hasPrefix("[User #") || line.hasPrefix("[Delegated from ")
                || line.hasSuffix("-token budget.]") || line.hasSuffix("its end follows.]"))
        }
        return emptyBodies.contains(line) || isFirst && line.hasPrefix(">")
    }
}
