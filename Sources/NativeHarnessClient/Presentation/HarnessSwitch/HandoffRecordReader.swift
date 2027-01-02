import Foundation

enum HandoffRecordReader {
    struct Part {
        var kind: ContextBundleSectionKind?
        var lines: [Substring]
    }

    typealias Piece = (style: HandoffRecord.Style, speaker: String?, text: String)

    private static let order: [ContextBundleSectionKind] = [
        .initialRequest, .userInstructionsAndDecisions, .recentConversation, .changedFiles, .localArchiveSearchNote,
    ]

    static func parts(of body: String) -> [Part] {
        var parts = [Part(kind: nil, lines: [])]
        var next = 0
        var followsBlank = true
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if followsBlank, line.hasPrefix("## "), let found = order.indices.dropFirst(next).first(where: {
                ContextBundleBuilder.titles(of: order[$0]).contains(String(line.dropFirst(3)))
            }) {
                parts.append(Part(kind: order[found], lines: []))
                next = found + 1
            } else {
                parts[parts.count - 1].lines.append(line)
            }
            followsBlank = line.isEmpty
        }
        return parts
    }

    static func entries(of part: Part) -> [Piece] {
        switch part.kind {
        case .initialRequest: request(part.lines)
        case .userInstructionsAndDecisions: instructions(part.lines)
        case .recentConversation: conversation(part.lines)
        case .changedFiles: files(part.lines)
        case .localArchiveSearchNote, .custom, nil: pieces(.words, nil, part.lines, isEscaped: false)
        }
    }

    private static func request(_ lines: [Substring]) -> [Piece] {
        guard let first = lines.first, first.hasPrefix("[Delegated from "), first.hasSuffix("]") else {
            return pieces(.words, nil, lines)
        }
        return pieces(.words, sender(in: first) ?? L10n.string("Another task"), lines.dropFirst())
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
            return pieces(.quote, L10n.string("AI"), quoted.map { $0.dropFirst($0.hasPrefix("> ") ? 2 : 1) }, isEscaped: false)
                + pieces(.words, L10n.string("You"), lines.dropFirst(1 + quoted.count))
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

    private static func speaker(_ line: Substring) -> (HandoffRecord.Style, String)? {
        guard line.hasPrefix("**"), line.hasSuffix(":**"), line.count > 5 else { return nil }
        let label = line.dropFirst(2).dropLast(3)
        switch label {
        case "User": return (.words, L10n.string("You"))
        case "Assistant": return (.reply, L10n.string("AI"))
        case "Assistant (Plan)": return (.reply, L10n.string("Plan"))
        default: break
        }
        if label.hasPrefix("Scheduled Task") { return (.words, sender(in: label) ?? L10n.string("Scheduled task")) }
        let others = ["Delegated from ", "Task Message", "External Agent", "Task Notification"]
        guard others.contains(where: { label.hasPrefix($0) }) else { return nil }
        return (.words, sender(in: label) ?? L10n.string("Another task"))
    }

    private static func sender(in head: Substring) -> String? {
        guard let open = head.firstIndex(of: "\""), let close = head.lastIndex(of: "\"") else { return nil }
        let name = open < close ? head[head.index(after: open)..<close] : ""
        return name.isEmpty ? nil : L10n.format("From %@", String(name))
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

    private static func pieces(_ style: HandoffRecord.Style, _ speaker: String?, _ lines: some Collection<Substring>,
                               isEscaped: Bool = true) -> [Piece] {
        var rest = lines.drop { $0.isEmpty }
        var pieces: [Piece] = []
        if let note = rest.first.flatMap(note) {
            pieces.append((.note, speaker, note))
            rest = rest.dropFirst()
        }
        let text = rest.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !text.isEmpty {
            pieces.append((style, pieces.isEmpty ? speaker : nil, isEscaped ? ContextBundleStructure.unescaped(text) : text))
        }
        return pieces
    }

    private static func note(_ line: Substring) -> String? {
        if ContextBundleBuilder.emptyBodies.contains(String(line)) { return L10n.string("None") }
        guard line.hasPrefix("["), line.hasSuffix("-token budget.]") || line.hasSuffix("its end follows.]") else { return nil }
        if line.hasPrefix("[Initial request omitted") { return L10n.string("The first request was left out.") }
        if line.hasPrefix("[Beginning of this reply omitted") { return L10n.string("The beginning of this reply was left out.") }
        guard let count = Int(line.drop { $0 != ":" }.dropFirst(2).prefix { $0.isNumber }) else { return nil }
        if line.hasPrefix("[Earlier person messages omitted: ") { return HarnessHandoffState.omittedMessages(count) }
        if line.hasPrefix("[Earlier agent replies omitted: ") { return HarnessHandoffState.omittedReplies(count) }
        if line.hasPrefix("[Earlier changed files omitted: ") {
            return L10n.counted(count, "%lld older changed file was left out.", "%lld older changed files were left out.")
        }
        return nil
    }
}
