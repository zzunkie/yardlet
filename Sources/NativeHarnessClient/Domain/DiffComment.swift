import Foundation

struct DiffComment: Codable, Equatable, Identifiable, Sendable {
    enum Side: String, Codable, Sendable {
        case left, right

        var letter: String { self == .left ? "L" : "R" }
    }

    struct Anchor: Codable, Equatable, Hashable, Sendable {
        var side: Side
        var line: Int
    }

    var id: UUID
    var path: String
    var workspaceRoot: String?
    var start: Anchor
    var end: Anchor
    var diffHunk: String?
    var body: String

    init(id: UUID = UUID(), path: String, workspaceRoot: String?, start: Anchor, end: Anchor,
         diffHunk: String?, body: String) {
        self.id = id
        self.path = path
        self.workspaceRoot = workspaceRoot
        self.start = start
        self.end = end
        self.diffHunk = diffHunk
        self.body = body
    }

    static func range(from first: Anchor, to last: Anchor) -> (start: Anchor, end: Anchor) {
        guard first.side == last.side else { return (first, last) }
        return (Anchor(side: first.side, line: min(first.line, last.line)),
                Anchor(side: first.side, line: max(first.line, last.line)))
    }

    var isSingleLine: Bool { start == end }

    var sideLabel: String {
        start.side == end.side ? end.side.letter : "\(start.side.letter)-\(end.side.letter)"
    }

    var linesLabel: String {
        if start.side != end.side {
            return "\(start.side.letter)\(start.line)-\(end.side.letter)\(end.line)"
        }
        let low = min(start.line, end.line), high = max(start.line, end.line)
        return low == high ? String(high) : "\(low)-\(high)"
    }

    var lineTitle: String {
        isSingleLine
            ? L10n.format("Local comment on line %@", "\(end.side.letter)\(end.line)")
            : L10n.format("Local comment on lines %@ to %@", "\(start.side.letter)\(start.line)",
                          "\(end.side.letter)\(end.line)")
    }

    func hasSameContent(as other: DiffComment) -> Bool {
        var copy = other
        copy.id = id
        return copy == self
    }
}

enum DiffCommentPrompt {
    static let header = "# Diff comments:"
    private static let commentHeader = "## User Comment "
    private static let requestMarker = "\n" + CodexUserPrompt.marker + "\n"

    static func section(_ comments: [DiffComment]) -> String {
        var text = "\n\(header)\n"
        for (index, comment) in comments.enumerated() {
            text += "\n\(commentHeader)\(index + 1)\n"
            text += "File: \(comment.path)\n"
            if let root = comment.workspaceRoot { text += "Workspace: \(root)\n" }
            text += "Side: \(comment.sideLabel)\n"
            text += "Lines: \(comment.linesLabel)\n"
            if let hunk = comment.diffHunk, !hunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text += "Diff hunk:\n```diff\n\(hunk)\n```\n"
            }
            text += "Comment:\n\(comment.body)\n"
        }
        return text
    }

    static func message(comments: [DiffComment], browserComments: [BrowserComment] = [],
                        browserImageNumbers: [Int?] = [], request: String) -> String {
        guard !comments.isEmpty || !browserComments.isEmpty else { return request }
        var text = comments.isEmpty ? "" : section(comments)
        if !browserComments.isEmpty {
            text += BrowserCommentPrompt.section(browserComments, firstNumber: comments.count + 1,
                                                 imageNumbers: browserImageNumbers)
        }
        return text + requestMarker + request + "\n"
    }

    static func parse(_ text: String, images: [URL] = [])
        -> (comments: [DiffComment], browserComments: [BrowserComment], request: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(header + "\n") || trimmed.hasPrefix(BrowserCommentPrompt.header + "\n") else { return nil }
        var rest = Substring("\n" + trimmed + "\n")
        var comments: [DiffComment] = []
        if rest.hasPrefix("\n\(header)\n") { rest = rest.dropFirst(header.count + 2) }
        while rest.hasPrefix("\n\(commentHeader)\(comments.count + 1)\nFile: ") {
            rest = rest.dropFirst("\n\(commentHeader)\(comments.count + 1)\n".count)
            guard let path = take("File: ", from: &rest) else { return nil }
            let root = take("Workspace: ", from: &rest)
            guard let side = take("Side: ", from: &rest), let lines = take("Lines: ", from: &rest),
                  let (start, end) = anchors(side: side, lines: lines) else { return nil }
            var hunk: String?
            if rest.hasPrefix("Diff hunk:\n```diff\n") {
                rest = rest.dropFirst("Diff hunk:\n```diff\n".count)
                guard let close = rest.range(of: "\n```\nComment:\n") else { return nil }
                hunk = String(rest[..<close.lowerBound])
                rest = rest[close.lowerBound...].dropFirst("\n```\n".count)
            }
            guard rest.hasPrefix("Comment:\n") else { return nil }
            rest = rest.dropFirst("Comment:\n".count)
            let ends = ["\n\n\(commentHeader)\(comments.count + 2)\n", "\n\n\(BrowserCommentPrompt.header)\n", "\n" + requestMarker]
            guard let bodyEnd = ends.compactMap({ rest.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound })
            else { return nil }
            let body = rest[..<bodyEnd.lowerBound]
            guard !body.split(separator: "\n").contains(where: startsBlock) else { return nil }
            comments.append(DiffComment(path: path, workspaceRoot: root, start: start, end: end,
                                        diffHunk: hunk, body: String(body)))
            rest = rest[bodyEnd.lowerBound...].dropFirst()
        }
        let browser = BrowserCommentPrompt.read(from: &rest, firstNumber: comments.count + 1) ?? []
        guard !comments.isEmpty || !browser.isEmpty, rest.hasPrefix(requestMarker) else { return nil }
        let request = String(rest.dropFirst(requestMarker.count).dropLast())
        guard message(comments: comments, browserComments: browser.map(\.comment), browserImageNumbers: browser.map(\.imageNumber),
                      request: request).trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return nil }
        let browserComments = browser.map { read in
            var comment = read.comment
            if let number = read.imageNumber, images.indices.contains(number - 1) { comment.image = images[number - 1] }
            return comment
        }
        return (comments, browserComments, request)
    }

    private static func startsBlock(_ line: Substring) -> Bool {
        line.hasPrefix("## Comment") || line.hasPrefix("## User Comment") || line.hasPrefix("## Requested annotation")
            || CodexUserPrompt.markers.contains { line.hasPrefix($0) }
            || CodexUserPrompt.appSectionOpeners.contains(line.trimmingCharacters(in: .whitespaces))
    }

    private static func take(_ key: String, from rest: inout Substring) -> String? {
        guard rest.hasPrefix(key), let end = rest.firstIndex(of: "\n") else { return nil }
        let value = String(rest[rest.index(rest.startIndex, offsetBy: key.count)..<end])
        rest = rest[rest.index(after: end)...]
        return value
    }

    private static func anchors(side: String, lines: String) -> (DiffComment.Anchor, DiffComment.Anchor)? {
        func named(_ letter: Substring) -> DiffComment.Side? {
            letter == "L" ? .left : letter == "R" ? .right : nil
        }
        if let crossing = lines.wholeMatch(of: /([LR])(\d+)-([LR])(\d+)/) {
            guard let first = named(crossing.1), let last = named(crossing.3), first != last,
                  side == "\(crossing.1)-\(crossing.3)",
                  let from = Int(crossing.2), let to = Int(crossing.4) else { return nil }
            return (.init(side: first, line: from), .init(side: last, line: to))
        }
        guard let one = named(Substring(side)) else { return nil }
        if let range = lines.wholeMatch(of: /(\d+)-(\d+)/), let low = Int(range.1), let high = Int(range.2), low < high {
            return (.init(side: one, line: low), .init(side: one, line: high))
        }
        guard let line = Int(lines), line > 0 else { return nil }
        return (.init(side: one, line: line), .init(side: one, line: line))
    }
}

extension DiffComment {
    static func countTitle(_ count: Int) -> String {
        count == 1 ? L10n.string("1 attached comment") : L10n.format("%lld attached comments", count)
    }

    static func help(_ comments: [DiffComment]) -> String {
        comments.map { $0.summary(limit: 160) }.joined(separator: "\n")
    }

    func summary(limit: Int) -> String {
        let words = body.split(whereSeparator: \.isNewline).joined(separator: " ")
        let snippet = words.count > limit ? String(words.prefix(limit - 1)) + "…" : words
        return "\(path):\(linesLabel) — \(snippet)"
    }
}
