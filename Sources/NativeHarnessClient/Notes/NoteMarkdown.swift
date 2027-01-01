import Foundation

struct NoteLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case text, blank, heading(Int), bullet, numbered, task(isDone: Bool), quote, fence, code, image(String)
    }

    let range: NSRange
    let kind: Kind
    let marker: NSRange

    var box: NSRange? {
        guard case .task = kind else { return nil }
        return NSRange(location: marker.location + marker.length - 4, length: 3)
    }
}

enum NoteFormat: String, CaseIterable, Identifiable, Sendable {
    case heading1, heading2, body, bulleted, numbered, task, code

    var id: Self { self }

    var title: String {
        switch self {
        case .heading1: L10n.string("Heading")
        case .heading2: L10n.string("Subheading")
        case .body: L10n.string("Body")
        case .bulleted: L10n.string("Bulleted List")
        case .numbered: L10n.string("Numbered List")
        case .task: L10n.string("Checklist")
        case .code: L10n.string("Code Block")
        }
    }

    fileprivate var prefix: String {
        switch self {
        case .heading1: "# "
        case .heading2: "## "
        case .bulleted: "- "
        case .numbered: "1. "
        case .task: "- [ ] "
        case .body, .code: ""
        }
    }

    fileprivate func matches(_ kind: NoteLine.Kind) -> Bool {
        switch (self, kind) {
        case (.heading1, .heading(1)), (.heading2, .heading(2)), (.bulleted, .bullet), (.numbered, .numbered),
             (.task, .task), (.code, .code), (.code, .fence): true
        default: false
        }
    }
}

enum NoteMarkdown {
    static func lines(in text: String) -> [NoteLine] {
        let string = text as NSString
        var lines: [NoteLine] = []
        var location = 0
        var inCode = false
        while location < string.length || (location == string.length && (lines.isEmpty || text.hasSuffix("\n"))) {
            var end = 0, contentsEnd = 0
            string.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            let line = string.substring(with: range)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCode.toggle()
                lines.append(NoteLine(range: range, kind: .fence, marker: range))
            } else if inCode {
                lines.append(NoteLine(range: range, kind: .code, marker: NSRange(location: location, length: 0)))
            } else {
                let (kind, markerLength) = classify(line)
                lines.append(NoteLine(range: range, kind: kind, marker: NSRange(location: location, length: markerLength)))
            }
            guard end > location else { break }
            location = end
        }
        return lines
    }

    static func classify(_ line: String) -> (NoteLine.Kind, Int) {
        let utf16 = Array(line.utf16)
        let indent = utf16.prefix { $0 == 32 || $0 == 9 }.count
        let rest = String(decoding: utf16.dropFirst(indent), as: UTF16.self)
        if rest.trimmingCharacters(in: .whitespaces).isEmpty { return (.blank, 0) }
        if let level = headingLevel(rest) { return (.heading(level), indent + level + 1) }
        for (marker, isDone) in [("- [ ] ", false), ("* [ ] ", false), ("- [x] ", true), ("- [X] ", true), ("* [x] ", true)]
            where rest.hasPrefix(marker) {
            return (.task(isDone: isDone), indent + marker.utf16.count)
        }
        for marker in ["- ", "* ", "+ "] where rest.hasPrefix(marker) { return (.bullet, indent + 2) }
        if rest.hasPrefix("> ") { return (.quote, indent + 2) }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count < 10 {
            let after = rest.dropFirst(digits.count)
            if after.hasPrefix(". ") || after.hasPrefix(") ") { return (.numbered, indent + digits.utf16.count + 2) }
        }
        if let source = imageSource(rest) { return (.image(source), 0) }
        return (.text, 0)
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    static func imageSource(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"), let middle = trimmed.range(of: "](") else { return nil }
        let source = trimmed[middle.upperBound..<trimmed.index(before: trimmed.endIndex)]
        guard !source.isEmpty, !source.contains(" ") || source.hasPrefix("<") else { return nil }
        return String(source).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
    }

    static func imageReference(to name: String) -> String {
        let source = name.contains(" ") || name.contains("(") || name.contains(")") ? "<\(name)>" : name
        return "![](\(source))"
    }

    static func continuation(of line: NoteLine, in text: String, caret: NSRange) -> (range: NSRange, replacement: String)? {
        let marker = (text as NSString).substring(with: line.marker)
        let isEmptyItem = line.marker.length > 0 && NSMaxRange(line.range) == NSMaxRange(line.marker)
        let next: String
        switch line.kind {
        case .bullet, .quote: next = marker
        case .task: next = marker.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
        case .numbered:
            let digits = marker.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }
            let indent = String(marker.prefix { $0 == " " || $0 == "\t" })
            let mark = marker.trimmingCharacters(in: .whitespaces).dropFirst(digits.count).prefix(1)
            next = indent + "\((Int(digits) ?? 0) + 1)" + mark + " "
        default: return nil
        }
        return isEmptyItem ? (line.marker, "") : (caret, "\n" + next)
    }

    static func toggledTask(in text: String, at location: Int) -> (range: NSRange, replacement: String)? {
        guard let line = lines(in: text).first(where: { NSLocationInRange(location, $0.range) || location == NSMaxRange($0.range) }),
              case let .task(isDone) = line.kind, let box = line.box else { return nil }
        return (box, isDone ? "[ ]" : "[x]")
    }

    static func applying(_ format: NoteFormat, to text: String,
                         selection: NSRange) -> (range: NSRange, replacement: String, selection: NSRange)? {
        let all = lines(in: text)
        let touched = all.filter { line in
            NSIntersectionRange(line.range, selection).length > 0 || NSLocationInRange(selection.location, line.range)
                || selection.location == NSMaxRange(line.range)
                || (selection.length > 0 && NSLocationInRange(line.range.location, selection))
        }
        guard let first = touched.first, let last = touched.last else { return nil }
        let string = text as NSString
        let span = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let replacement: String
        if format == .code {
            if touched.allSatisfy({ format.matches($0.kind) }) {
                replacement = touched.filter { $0.kind != .fence }.map { string.substring(with: $0.range) }.joined(separator: "\n")
            } else {
                let body = touched.map { string.substring(with: $0.range) }.joined(separator: "\n")
                replacement = "```\n" + body + "\n```"
            }
        } else {
            let removes = touched.allSatisfy { format.matches($0.kind) } || format == .body
            replacement = touched.enumerated().map { index, line in
                let content = string.substring(with: NSRange(location: NSMaxRange(line.marker),
                                                             length: NSMaxRange(line.range) - NSMaxRange(line.marker)))
                guard !removes else { return content }
                return (format == .numbered ? "\(index + 1). " : format.prefix) + content
            }.joined(separator: "\n")
        }
        let length = (replacement as NSString).length
        let caret = NSRange(location: span.location + length, length: 0)
        return (span, replacement, selection.length == 0 ? caret : NSRange(location: span.location, length: length))
    }

    static func paragraph(around range: NSRange, in text: String) -> NSRange {
        let touched = lines(in: text).filter { line in
            NSLocationInRange(range.location, line.range) || range.location == NSMaxRange(line.range)
                || (line.range.location > range.location && line.range.location < NSMaxRange(range))
        }
        guard let first = touched.first, let last = touched.last else { return range }
        return NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
    }
}
