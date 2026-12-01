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
    case markdown(TranscriptMarkdownDocument)
    case table(DelimitedFilePreview)
    case sourceOnly

    // Parsing runs off-main. Also bound the amount of markup/AppKit layout any single block can create.
    static let markdownBytes = 128 * 1024

    static func canTryMarkdown(_ document: WorkspaceFileDocument) -> Bool {
        !document.isPartial && document.utf16Length <= markdownBytes && document.lineStarts.count <= 2_000
    }

    static func read(_ document: WorkspaceFileDocument, as kind: WorkspaceFilePreviewKind) -> Self {
        switch kind {
        case .markdown:
            guard canTryMarkdown(document), document.text.utf8.count <= markdownBytes else { return .sourceOnly }
            let markdown = TranscriptMarkdownDocument(document.text)
            guard markdown.blocks.allSatisfy({ $0.previewCost <= 400 }) else { return .sourceOnly }
            return .markdown(markdown)
        case .csv, .tsv:
            return .table(DelimitedFilePreview(document.text, separator: kind == .csv ? 44 : 9, isPartial: document.isPartial))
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
