import Foundation

enum WorkspaceFilePreviewKind: String, Sendable {
    case markdown, csv, tsv

    init?(path: String) {
        let ext = URL(filePath: path).pathExtension.lowercased()
        if MarkdownReviewDiff.extensions.contains(ext) { self = .markdown }
        else if let kind = Self(rawValue: ext) { self = kind }
        else { return nil }
    }

    var preferenceKey: String {
        self == .markdown ? "files.markdownView" : "files.delimitedView"
    }

    func preferredView(in defaults: UserDefaults) -> WorkspaceFileView {
        defaults.string(forKey: preferenceKey).flatMap(WorkspaceFileView.init(rawValue:)) ?? .preview
    }
}

enum WorkspaceFileView: String, Sendable {
    case preview, source
}

enum WorkspaceFilePreview: Sendable {
    case markdown(WorkspaceMarkdownFile)
    case table(DelimitedFilePreview)
    case sourceOnly

    /// Parsing runs off-main; the view lays out only the entries on screen (`WorkspaceMarkdownFile.entries`).
    static let markdownBytes = 1_048_576

    static func read(_ document: WorkspaceFileDocument, as kind: WorkspaceFilePreviewKind) -> Self {
        switch kind {
        case .markdown:
            guard !document.isPartial, document.utf16Length <= markdownBytes,
                  document.text.utf8.count <= markdownBytes,
                  let markdown = WorkspaceMarkdownFile(document.text) else { return .sourceOnly }
            return .markdown(markdown)
        case .csv, .tsv:
            return .table(DelimitedFilePreview(document.text, separator: kind == .csv ? 44 : 9, isPartial: document.isPartial))
        }
    }
}

/// A Markdown file as its preview shows it: its front matter, and its blocks as entries that a lazy stack lays
/// out only when they come on screen. A long top-level list is several entries of a few items each, and a long
/// table is the files' own table view, which reuses its cells; so a long document costs what is on screen.
struct WorkspaceMarkdownFile: Sendable {
    enum Entry: Sendable {
        /// A top-level block and where it is in `document.blocks`.
        case block(TranscriptMarkdownBlock, index: Int)
        /// Some items of a top-level list (a list of them alone, an ordered one starting at its first item's
        /// number): the first item's place in the whole list, and how many items the whole list has.
        case listItems(TranscriptMarkdownBlock, index: Int, offset: Int, count: Int)
        /// A long table's words, without their styles, in a reused-cell table.
        case table(DelimitedFilePreview, index: Int)
    }

    /// Items of a list in one entry.
    static let listItemsPerEntry = 12
    /// A table longer than this, or with more cells, is drawn by the files' table view.
    static let tableRows = 30
    static let tableCells = 240
    /// What one entry may cost to lay out (`previewCost`): only an extreme block, as one paragraph of tens of
    /// thousands of characters, is past it, and the file shows as source.
    static let entryCost = 1_500

    let frontMatter: [WorkspaceFrontMatter.Field]
    let document: TranscriptMarkdownDocument
    let entries: [Entry]

    init?(_ text: String) {
        let split = WorkspaceFrontMatter.split(text)
        frontMatter = split?.fields ?? []
        document = TranscriptMarkdownDocument(split.map { String($0.body) } ?? text)
        var entries: [Entry] = []
        for (index, block) in document.blocks.enumerated() {
            switch block {
            case let .unorderedList(items, isLoose) where items.count > Self.listItemsPerEntry:
                for offset in stride(from: 0, to: items.count, by: Self.listItemsPerEntry) {
                    let part = Array(items[offset..<min(items.count, offset + Self.listItemsPerEntry)])
                    entries.append(.listItems(.unorderedList(part, isLoose: isLoose), index: index, offset: offset, count: items.count))
                }
            case let .orderedList(start, items, isLoose) where items.count > Self.listItemsPerEntry:
                for offset in stride(from: 0, to: items.count, by: Self.listItemsPerEntry) {
                    let part = Array(items[offset..<min(items.count, offset + Self.listItemsPerEntry)])
                    entries.append(.listItems(.orderedList(start: start + offset, items: part, isLoose: isLoose),
                                              index: index, offset: offset, count: items.count))
                }
            case let .table(headers, rows, _)
                where rows.count > Self.tableRows || (rows.count + 1) * headers.count > Self.tableCells:
                entries.append(.table(DelimitedFilePreview(headers: headers.map(\.plainText),
                                                           rows: rows.map { $0.map(\.plainText) }), index: index))
            default:
                entries.append(.block(block, index: index))
            }
        }
        guard entries.allSatisfy({ $0.previewCost <= Self.entryCost }) else { return nil }
        self.entries = entries
    }
}

private extension WorkspaceMarkdownFile.Entry {
    var previewCost: Int {
        switch self {
        case let .block(block, _), let .listItems(block, _, _, _): block.previewCost
        case .table: 1
        }
    }
}

private extension TranscriptMarkdownBlock {
    var previewCost: Int {
        switch self {
        case let .orderedList(_, items, _), let .unorderedList(items, _):
            items.reduce(0) { $0 + 1 + $1.blocks.reduce(0) { $0 + $1.previewCost } }
        case let .blockQuote(blocks), let .details(_, _, blocks):
            blocks.reduce(1) { $0 + $1.previewCost }
        case let .table(headers, rows, _):
            headers.reduce(0) { $0 + $1.previewCost }
                + rows.reduce(0) { total, row in total + row.reduce(0) { $0 + $1.previewCost } }
        case let .paragraph(text), let .heading(_, text):
            text.previewCost
        case let .pictures(pictures):
            pictures.count
        default:
            1
        }
    }
}

private extension TranscriptInlineContent {
    var previewCost: Int { attributed.runs.count + attributed.characters.count / 64 + 1 }
}

/// The YAML front matter that starts many Markdown files (`---`, `key: value` lines, then `---` or `...`), read
/// as the fields a preview lists above the document. Only what front matter is written with is read: plain,
/// quoted and folded values, and lists in brackets or one item to a line; a nested mapping is shown as written.
/// A document that merely starts with a rule (`---`) has no key-value lines and is not front matter.
enum WorkspaceFrontMatter {
    struct Field: Equatable, Sendable {
        let key: String
        let value: Value
    }

    enum Value: Equatable, Sendable {
        case text(String)
        case list([String])
    }

    /// How far down the closing line is looked for.
    private static let lineLimit = 1_000

    /// The fields, and the document after the closing line.
    static func split(_ text: String) -> (fields: [Field], body: Substring)? {
        var rest = text[...]
        if rest.hasPrefix("\u{FEFF}") { rest = rest.dropFirst() }
        var lines: [Substring] = []
        var cursor = rest.startIndex
        var bodyStart: String.Index?
        // `split` would walk the whole document; read lines only until the closing one.
        while cursor < rest.endIndex, lines.count <= lineLimit {
            let end = rest[cursor...].firstIndex(where: \.isNewline) ?? rest.endIndex
            let line = rest[cursor..<end]
            let next = end < rest.endIndex ? rest.index(after: end) : end
            if lines.isEmpty {
                guard line.trimmingTrailingSpace == "---" else { return nil }
            } else if line.trimmingTrailingSpace == "---" || line.trimmingTrailingSpace == "..." {
                bodyStart = next
                break
            }
            lines.append(line)
            cursor = next
        }
        guard let bodyStart, let fields = fields(lines.dropFirst()), !fields.isEmpty else { return nil }
        return (fields, rest[bodyStart...])
    }

    private static func fields(_ lines: ArraySlice<Substring>) -> [Field]? {
        var entries: [(key: String, inline: String, children: [Substring])] = []
        for line in lines {
            let isBlank = line.allSatisfy { $0 == " " || $0 == "\t" }
            if isBlank || line.hasPrefix("#") {
                if isBlank, !entries.isEmpty { entries[entries.count - 1].children.append(line) }
                continue
            }
            if line.first == " " || line.first == "\t" || line.hasPrefix("- ") || line == "-" {
                guard !entries.isEmpty else { return nil }
                entries[entries.count - 1].children.append(line)
                continue
            }
            guard let (key, inline) = keyAndValue(line) else { return nil }
            entries.append((key, inline, []))
        }
        return entries.map { Field(key: $0.key, value: value(inline: $0.inline, children: $0.children)) }
    }

    /// `key: value`, the key unquoted.
    private static func keyAndValue(_ line: Substring) -> (String, String)? {
        guard let first = line.first, !"-[]{}>|*&!%@`,?".contains(first) else { return nil }
        var colon = line.startIndex
        while true {
            guard let found = line[colon...].firstIndex(of: ":") else { return nil }
            let after = line.index(after: found)
            if after == line.endIndex || line[after] == " " || line[after] == "\t" { colon = found; break }
            colon = after
        }
        var key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        if key.count >= 2, let quote = key.first, quote == "\"" || quote == "'", key.last == quote {
            key = String(key.dropFirst().dropLast())
        }
        guard !key.isEmpty, key.count <= 80, !key.contains("#") else { return nil }
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return (key, value)
    }

    private static func value(inline: String, children: [Substring]) -> Value {
        let inline = withoutComment(inline)
        var children = children
        while let last = children.last, last.allSatisfy({ $0 == " " || $0 == "\t" }) { children.removeLast() }
        let indent = children.filter { !$0.allSatisfy { $0 == " " || $0 == "\t" } }
            .map { $0.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
        let lines = children.map { String($0.dropFirst(min(indent, $0.prefix { $0 == " " || $0 == "\t" }.count))) }
        if let style = inline.first, style == "|" || style == ">", inline.dropFirst().allSatisfy({ "+-0123456789".contains($0) }) {
            if style == "|" { return .text(lines.joined(separator: "\n")) }
            // Folded: lines join with a space, and a blank line is a line break.
            return .text(lines.split(separator: "", omittingEmptySubsequences: false)
                .map { $0.joined(separator: " ") }.joined(separator: "\n"))
        }
        if inline.isEmpty, !lines.isEmpty {
            if lines.allSatisfy({ $0.isEmpty || $0.hasPrefix("- ") || $0 == "-" || $0.first == " " }), lines.first?.hasPrefix("-") == true {
                var items: [String] = []
                for line in lines where !line.isEmpty {
                    if line.hasPrefix("-") {
                        items.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                    } else {
                        items[items.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
                    }
                }
                return .list(items.map(scalar))
            }
            return .text(lines.joined(separator: "\n"))
        }
        if inline.hasPrefix("["), inline.hasSuffix("]"), children.isEmpty {
            return .list(flowItems(String(inline.dropFirst().dropLast())).map(scalar).filter { !$0.isEmpty })
        }
        let joined = ([inline] + lines.map { $0.trimmingCharacters(in: .whitespaces) }).filter { !$0.isEmpty }
            .joined(separator: " ")
        return .text(scalar(joined))
    }

    /// `text` without a comment: a `#` after white space, outside quotes.
    private static func withoutComment(_ text: String) -> String {
        var quote: Character?
        var escaped = false
        var previous: Character = " "
        for index in text.indices {
            let character = text[index]
            defer { previous = character }
            if let open = quote {
                if escaped { escaped = false } else if open == "\"", character == "\\" { escaped = true } else if character == open {
                    quote = nil
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#", previous == " " || previous == "\t" {
                return String(text[..<index]).trimmingCharacters(in: .whitespaces)
            }
        }
        return text
    }

    /// The items of a flow list, split at commas outside quotes.
    private static func flowItems(_ text: String) -> [String] {
        var items: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        for character in text {
            if let open = quote {
                if escaped { escaped = false } else if open == "\"", character == "\\" { escaped = true } else if character == open {
                    quote = nil
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "," {
                items.append(current)
                current = ""
                continue
            }
            current.append(character)
        }
        items.append(current)
        return items.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// A scalar's text: unquoted, or a plain one without its comment.
    private static func scalar(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if text.count >= 2, text.hasPrefix("'"), text.hasSuffix("'") {
            return String(text.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") {
            var result = ""
            var escaped = false
            for character in text.dropFirst().dropLast() {
                if escaped {
                    switch character {
                    case "n": result.append("\n")
                    case "t": result.append("\t")
                    default: result.append(character)
                    }
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else {
                    result.append(character)
                }
            }
            return result
        }
        return text
    }
}

private extension Substring {
    var trimmingTrailingSpace: Substring {
        var line = self
        while let last = line.last, last == " " || last == "\t" || last == "\r" { line = line.dropLast() }
        return line
    }
}

struct DelimitedFilePreview: Sendable {
    struct Limits: Sendable {
        var bytes = 2 * 1024 * 1024
        var rows = 5_000 // Data rows, plus the header.
        var columns = 128
        var cells = 100_000
        var cellBytes = 16 * 1024
    }

    enum Notice: Sendable { case limited, malformed }

    let headers: [String]
    let rows: [[String]]
    let columnCount: Int
    let notice: Notice?

    /// A table already read, as a Markdown table's words.
    init(headers: [String], rows: [[String]]) {
        self.headers = headers
        self.rows = rows
        columnCount = rows.reduce(headers.count) { Swift.max($0, $1.count) }
        notice = nil
    }

    init(_ text: String, separator: UInt8, isPartial: Bool = false, limits: Limits = .init()) {
        var parser = Parser(separator: separator, limits: limits)
        // Never copy or walk the rest of a large source. The extra byte distinguishes EOF from a cut.
        let bytes = Array(text.utf8.prefix(limits.bytes + 1))
        let hasMore = isPartial || bytes.count > limits.bytes
        let prefix = bytes.prefix(limits.bytes)
        let payload = prefix.starts(with: [0xEF, 0xBB, 0xBF]) ? prefix.dropFirst(3) : prefix
        parser.read(payload, hasMore: hasMore)
        headers = parser.records.first ?? []
        rows = Array(parser.records.dropFirst())
        columnCount = parser.columnCount
        notice = parser.notice
    }

    func cell(row: Int, column: Int) -> String {
        let fields = rows[row]
        return fields.indices.contains(column) ? fields[column] : ""
    }

    func rowOrder(column: Int, ascending: Bool) -> [Int] {
        rows.indices.sorted {
            let comparison = cell(row: $0, column: column).localizedStandardCompare(cell(row: $1, column: column))
            if comparison == .orderedSame { return $0 < $1 }
            return comparison == (ascending ? .orderedAscending : .orderedDescending)
        }
    }

    private struct Parser {
        enum Field { case start, bare, quoted, closed }

        let separator: UInt8
        let limits: Limits
        var records: [[String]] = []
        var notice: Notice?
        var columnCount = 0
        private var cellCount = 0
        private var field: [UInt8] = []
        private var row: [String] = []
        private var state = Field.start

        init(separator: UInt8, limits: Limits) {
            self.separator = separator
            self.limits = limits
        }

        mutating func read(_ bytes: ArraySlice<UInt8>, hasMore: Bool) {
            var skipsLF = false
            for byte in bytes {
                if skipsLF {
                    skipsLF = false
                    if byte == 10 { continue }
                }
                guard records.count <= limits.rows else { notice = .limited; return }
                if state != .quoted, byte == 10 || byte == 13 {
                    guard finishRow() else { return }
                    skipsLF = byte == 13
                } else if state != .quoted, byte == separator {
                    guard finishField() else { return }
                } else if byte == 34 {
                    switch state {
                    case .start: state = .quoted
                    case .quoted: state = .closed
                    case .closed:
                        state = .quoted
                        guard append(byte) else { return }
                    case .bare: notice = .malformed; return
                    }
                } else {
                    if state == .closed { notice = .malformed; return }
                    if state == .start { state = .bare }
                    guard append(byte) else { return }
                }
            }
            if hasMore { notice = .limited; return }
            if state == .quoted { notice = .malformed; return }
            if state != .start || !row.isEmpty { _ = finishRow() }
        }

        private mutating func append(_ byte: UInt8) -> Bool {
            guard field.count < limits.cellBytes else { notice = .limited; return false }
            field.append(byte)
            return true
        }

        private mutating func finishField() -> Bool {
            guard row.count < limits.columns, cellCount + row.count < limits.cells else {
                notice = .limited
                return false
            }
            row.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            state = .start
            return true
        }

        private mutating func finishRow() -> Bool {
            guard finishField() else { return false }
            columnCount = max(columnCount, row.count)
            cellCount += row.count
            records.append(row)
            row = []
            return true
        }
    }
}

/// Resolve the document's links lexically. A host path never consults this Mac's filesystem.
enum WorkspaceMarkdownLinks {
    static func fileURL(_ url: URL, relativeTo folder: URL) -> URL? {
        guard !url.relativeString.hasPrefix("#") else { return nil }
        let directory = URL(filePath: folder.path(percentEncoded: false), directoryHint: .isDirectory)
        let target = url.scheme == nil ? URL(string: url.relativeString, relativeTo: directory)?.absoluteURL : url
        guard let target, target.isFileURL, ["", "localhost"].contains(target.host()?.lowercased() ?? "") else { return nil }
        return target
    }

    static func hostLocation(_ target: URL, in workspace: URL) -> WorkspaceFileLocation {
        let path = target.standardizedFileURL.path(percentEncoded: false)
        let root = workspace.standardizedFileURL
        let relative = PathRules.current.relativePath(of: URL(filePath: path), in: root) ?? path
        let coordinates = target.fragment?.firstMatch(of: /^L?([0-9]+)(?:C([0-9]+))?(?:-L?[0-9]+)?$/)
        return WorkspaceFileLocation(relativePath: relative, line: coordinates.flatMap { Int($0.1) },
            column: coordinates?.2.flatMap { Int($0) })
    }
}
