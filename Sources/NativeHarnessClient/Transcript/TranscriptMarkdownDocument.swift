import Foundation
import Markdown

enum TranscriptMarkdownBlock: Equatable, Sendable {
    case paragraph(TranscriptInlineContent)
    case heading(level: Int, text: TranscriptInlineContent)
    case unorderedList([TranscriptMarkdownListItem], isLoose: Bool = false)
    case orderedList(start: Int, items: [TranscriptMarkdownListItem], isLoose: Bool = false)
    case blockQuote([TranscriptMarkdownBlock])
    case code(language: String?, text: String)
    /// A ```` ```mermaid ```` block whose closing fence has come: its source, which the Mac draws as a diagram
    /// and elsewhere is the code block it is. One still streaming, without its closing fence, or empty is `.code`.
    case mermaid(String)
    case table(headers: [TranscriptInlineContent], rows: [[TranscriptInlineContent]], alignments: [TranscriptTableAlignment] = [])
    case divider
    /// The pictures a paragraph shows (`![alt](source)`), one after another between its words.
    case pictures([TranscriptMarkdownPicture])
    // The cards a Codex message's directives draw (`CodexMessageDirectives`).
    case suggestedTask(CodexSuggestedTask)
    /// A disclosure: its summary, whether it starts open, and the Markdown inside it.
    case details(summary: String, isOpen: Bool, blocks: [TranscriptMarkdownBlock])
    case reviewComments([CodexReviewComment])
    case visualization(CodexVisualization)
}

/// How a message's Markdown is read. A Codex message also holds the directives the Codex app draws.
enum TranscriptMarkdownDialect: Equatable, Sendable {
    case standard
    case codex
}

struct TranscriptMarkdownListItem: Equatable, Sendable, ExpressibleByStringLiteral {
    let blocks: [TranscriptMarkdownBlock]
    let checked: Bool?

    init(blocks: [TranscriptMarkdownBlock], checked: Bool? = nil) {
        self.blocks = blocks
        self.checked = checked
    }

    init(stringLiteral value: String) {
        self.init(blocks: [.paragraph(TranscriptInlineContent(stringLiteral: value))])
    }
}

enum TranscriptTableAlignment: Equatable, Sendable {
    case leading, center, trailing
}

/// A picture a message's Markdown shows: `![alt](source "title")`, or a link around one alone
/// (`[![alt](source)](link)`), as both apps draw an image an answer names.
struct TranscriptMarkdownPicture: Equatable, Sendable {
    /// The source as written: a path, a `file:` or `data:` address, or a web address.
    var source: String
    var alt: String
    var title: String? = nil
    /// The link around the picture, if any.
    var link: String? = nil

    /// What names the picture where it is not drawn: its description, or the last part of its source.
    var label: String {
        let alt = alt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !alt.isEmpty { return alt }
        if source.hasPrefix("data:") { return L10n.string("Image") }
        let path = source.split(separator: "?", maxSplits: 1).first.map(String.init) ?? source
        return path.split(separator: "/").last.map(String.init)?.removingPercentEncoding ?? source
    }
}

/// The blocks messages' Markdown was read into, by the source each was read from: their top-level
/// blocks and the items of their top-level lists. Reading a message again, as it streams or as its row
/// comes back into view, keeps those whose source is unchanged as the very same values instead of
/// building them anew, so a reading costs what changed rather than the whole message. Besides the
/// building, that spares every comparison after it: SwiftUI and the text view compare a message's
/// blocks with the ones they drew, and two equal `AttributedString`s compare in an instant when they
/// share storage, but character by character, at about 140 ns a character, when they do not.
///
/// One store serves every message (`shared`): the conversation's list puts a row's view away when it
/// leaves the screen, and a store of the view's own would go with it. It holds a bounded amount of
/// source and lets go of the rest, and of everything when memory runs low; `NSCache` is safe to use
/// from any thread.
///
/// A block's reading depends on its own source alone, except where a link reference definition
/// elsewhere in the message resolves a link; a message that may hold one is read whole.
final class TranscriptMarkdownReadings: @unchecked Sendable {
    static let shared = TranscriptMarkdownReadings()

    private final class Kept<Value> {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private let blocks = NSCache<NSString, Kept<TranscriptMarkdownBlock>>()
    private let items = NSCache<NSString, Kept<TranscriptMarkdownListItem>>()

    /// - Parameter sourceLimit: how much source, in UTF-16 units, each kind of reading keeps.
    init(sourceLimit: Int = 2_000_000) {
        blocks.totalCostLimit = sourceLimit
        items.totalCostLimit = sourceLimit
    }

    fileprivate func block(_ source: Substring, read: () -> TranscriptMarkdownBlock) -> TranscriptMarkdownBlock {
        Self.kept(source, in: blocks, read: read)
    }

    fileprivate func item(_ source: Substring, read: () -> TranscriptMarkdownListItem) -> TranscriptMarkdownListItem {
        Self.kept(source, in: items, read: read)
    }

    private static func kept<Value>(_ source: Substring, in cache: NSCache<NSString, Kept<Value>>,
                                     read: () -> Value) -> Value {
        let key = String(source) as NSString
        if let kept = cache.object(forKey: key) { return kept.value }
        let value = read()
        cache.setObject(Kept(value), forKey: key, cost: key.length)
        return value
    }
}

struct TranscriptMarkdownDocument: Equatable, Sendable {
    let blocks: [TranscriptMarkdownBlock]

    /// - Parameter readings: the blocks earlier readings kept, which this reading reuses and adds to.
    init(_ source: String, dialect: TranscriptMarkdownDialect = .standard, readings: TranscriptMarkdownReadings? = nil) {
        // A source that holds the emphasis mark itself is read as written; keep its blocks apart from marked ones.
        let reading = source.contains("]:") || source.unicodeScalars.contains(TranscriptCJKEmphasis.mark) ? nil : readings
        switch dialect {
        case .standard: blocks = Self.blocks(source, reading: reading)
        case .codex: blocks = Self.codexBlocks(source, depth: 0, reading: reading)
        }
    }

    private final class CopyLocations {
        var previewLines: [Int] = []
        var requestedLine: Int?
        var fullBlock: TranscriptMarkdownBlock?

        func record(_ block: TranscriptMarkdownBlock, at line: Int) {
            if requestedLine == nil {
                previewLines.append(line)
            } else if requestedLine == line {
                fullBlock = block
            }
        }
    }

    static func completeBlock(at path: [Int], preview: String, source: String,
                              dialect: TranscriptMarkdownDialect) -> TranscriptMarkdownBlock? {
        let locations = CopyLocations()
        func read(_ text: String) -> [TranscriptMarkdownBlock] {
            switch dialect {
            case .standard: blocks(text, reading: nil, locations: locations)
            case .codex: codexBlocks(text, depth: 0, reading: nil, locations: locations)
            }
        }
        let visible = read(preview)
        var lines = locations.previewLines.makeIterator()
        var line: Int?
        func visit(_ blocks: [TranscriptMarkdownBlock], parent: [Int]) {
            for (index, block) in blocks.enumerated() {
                let current = parent + [index]
                switch block {
                case .code, .mermaid, .table:
                    let start = lines.next()
                    if current == path { line = start; return }
                case let .details(_, _, children), let .blockQuote(children):
                    visit(children, parent: current)
                case let .orderedList(_, items, _), let .unorderedList(items, _):
                    for (item, value) in items.enumerated() { visit(value.blocks, parent: current + [item]) }
                default: break
                }
                if line != nil { return }
            }
        }
        visit(visible, parent: [])
        guard let line else { return nil }
        locations.requestedLine = line
        _ = read(source)
        return locations.fullBlock
    }

    private typealias Reading = TranscriptMarkdownReadings

    private static func blocks(_ source: String, reading: Reading?, locations: CopyLocations? = nil,
                               lineOffset: Int = 0) -> [TranscriptMarkdownBlock] {
        let (source, isMarked) = TranscriptCJKEmphasis.prepare(source)
        let document = Document(parsing: source, options: [.disableSmartOpts])
        let context = SourceContext(source, isMarked: isMarked, locations: locations, lineOffset: lineOffset)
        return document.children.flatMap { markup -> [TranscriptMarkdownBlock] in
            if let target = locations?.requestedLine, let range = markup.range,
               !(range.lowerBound.line...range.upperBound.line).contains(target - lineOffset) { return [] }
            // A paragraph with pictures is its words and its pictures in turn; it is read anew each time.
            if let paragraph = markup as? Paragraph, let split = context.pictureBlocks(paragraph) { return split }
            return [context.topLevelBlock(markup, reading: reading)]
        }
    }

    /// A Codex message's Markdown with its directive cards in place; a disclosure's Markdown is read the
    /// same way, to a bounded depth.
    private static func codexBlocks(_ source: String, depth: Int, reading: Reading?, locations: CopyLocations? = nil,
                                    lineOffset: Int = 0) -> [TranscriptMarkdownBlock] {
        guard depth < 8 else { return blocks(source, reading: reading, locations: locations, lineOffset: lineOffset) }
        return CodexMessageDirectives.locatedBlocks(source).flatMap { block, line -> [TranscriptMarkdownBlock] in
            let offset = lineOffset + line
            switch block {
            case let .markdown(text): return blocks(text, reading: reading, locations: locations, lineOffset: offset)
            case let .suggestedTask(task):
                if let target = locations?.requestedLine, target > offset {
                    _ = blocks(task.prompt, reading: nil, locations: locations, lineOffset: offset)
                }
                return [.suggestedTask(task)]
            case let .details(summary, isOpen, body):
                let children = codexBlocks(body, depth: depth + 1, reading: reading, locations: locations, lineOffset: offset)
                return [.details(summary: summary, isOpen: isOpen, blocks: children)]
            case let .reviewComments(comments): return [.reviewComments(comments)]
            case let .visualization(visualization): return [.visualization(visualization)]
            }
        }
    }

    /// A path includes the item index between a list block and its child block.
    func block(at path: [Int]) -> TranscriptMarkdownBlock? {
        var children = blocks
        var cursor = 0
        while cursor < path.count {
            guard children.indices.contains(path[cursor]) else { return nil }
            let block = children[path[cursor]]
            cursor += 1
            if cursor == path.count { return block }
            switch block {
            case let .blockQuote(quoted), let .details(_, _, quoted): children = quoted
            case let .unorderedList(items, _), let .orderedList(_, items, _):
                guard items.indices.contains(path[cursor]) else { return nil }
                children = items[path[cursor]].blocks
                cursor += 1
            default: return nil
            }
        }
        return nil
    }

    private struct SourceContext {
        let source: String
        let lines: [Substring]
        let endings: [String]
        /// Whether `TranscriptCJKEmphasis` put marks in the source, which the words read leave out.
        let isMarked: Bool

        let locations: CopyLocations?
        let lineOffset: Int

        init(_ source: String, isMarked: Bool, locations: CopyLocations?, lineOffset: Int) {
            self.locations = locations
            self.lineOffset = lineOffset
            self.source = source
            self.isMarked = isMarked
            // CommonMark source positions count CR, LF and CRLF, not Unicode separators.
            let lines = source.split(omittingEmptySubsequences: false) {
                $0 == "\r" || $0 == "\n" || $0 == "\r\n"
            }
            self.lines = lines
            endings = lines.indices.map { index in
                let end = index + 1 < lines.count ? lines[index + 1].startIndex : source.endIndex
                return String(source[lines[index].endIndex..<end])
            }
        }

        /// A block of the document itself, kept from the earlier reading when its source is unchanged;
        /// a list's items likewise.
        func topLevelBlock(_ markup: any Markup, reading: Reading?) -> TranscriptMarkdownBlock {
            guard let reading, let key = text(of: markup) else { return block(markup, depth: 0) }
            return reading.block(key) {
                switch markup {
                case let list as UnorderedList:
                    .unorderedList(list.listItems.map { topLevelItem($0, reading: reading) }, isLoose: isLoose(list))
                case let list as OrderedList:
                    .orderedList(start: Int(list.startIndex), items: list.listItems.map { topLevelItem($0, reading: reading) },
                                 isLoose: isLoose(list))
                default:
                    block(markup, depth: 0)
                }
            }
        }

        private func topLevelItem(_ markup: ListItem, reading: Reading) -> TranscriptMarkdownListItem {
            guard let key = text(of: markup) else { return item(markup, depth: 0) }
            return reading.item(key) { item(markup, depth: 0) }
        }

        /// The whole lines `markup` was read from, with the line breaks between them.
        private func text(of markup: any Markup) -> Substring? {
            guard let range = markup.range else { return nil }
            let first = range.lowerBound.line - 1, last = min(lines.count, range.upperBound.line) - 1
            guard lines.indices.contains(first), first <= last else { return nil }
            return source[lines[first].startIndex..<lines[last].endIndex]
        }

        func block(_ markup: any Markup, depth: Int) -> TranscriptMarkdownBlock {
            // Bound the native view tree; unusually deep content remains readable as source.
            guard depth < 24 else { return .paragraph(TranscriptInlineContent(plainText: sourceText(markup))) }
            switch markup {
            case let paragraph as Paragraph:
                return .paragraph(inline(paragraph))
            case let heading as Heading:
                return .heading(level: heading.level, text: inline(heading))
            case let list as UnorderedList:
                return .unorderedList(list.listItems.map { item($0, depth: depth) }, isLoose: isLoose(list))
            case let list as OrderedList:
                return .orderedList(start: Int(list.startIndex), items: list.listItems.map { item($0, depth: depth) }, isLoose: isLoose(list))
            case let quote as BlockQuote:
                return .blockQuote(quote.children.flatMap { blocks($0, depth: depth + 1) })
            case let code as CodeBlock:
                let text = removingMarks(codeText(code))
                let language = code.language.map(removingMarks)
                if language?.lowercased() == "mermaid", isClosedFence(code), !text.allSatisfy(\.isWhitespace) {
                    return located(.mermaid(text), at: markup)
                }
                return located(.code(language: language, text: text), at: markup)
            case let table as Table:
                let alignments: [TranscriptTableAlignment] = table.columnAlignments.map {
                    switch $0 {
                    case .center: .center
                    case .right: .trailing
                    default: .leading
                    }
                }
                return located(.table(headers: table.head.cells.map(inline), rows: table.body.rows.map { $0.cells.map(inline) },
                                      alignments: alignments), at: markup)
            case is ThematicBreak:
                return .divider
            default:
                return .paragraph(TranscriptInlineContent(plainText: sourceText(markup)))
            }
        }

        private func located(_ block: TranscriptMarkdownBlock, at markup: any Markup) -> TranscriptMarkdownBlock {
            if let locations, let line = markup.range?.lowerBound.line {
                locations.record(block, at: lineOffset + line)
            }
            return block
        }

        /// The blocks `markup` reads as: a paragraph with pictures is its words and its pictures in turn.
        private func blocks(_ markup: any Markup, depth: Int) -> [TranscriptMarkdownBlock] {
            if depth < 24, let paragraph = markup as? Paragraph, let split = pictureBlocks(paragraph) { return split }
            return [block(markup, depth: depth)]
        }

        /// A paragraph's words and pictures in the order written, or nil when it shows no picture. Consecutive
        /// pictures, with nothing but white space or a line break between them, are one block; the words around
        /// them keep their styles and links.
        func pictureBlocks(_ paragraph: Paragraph) -> [TranscriptMarkdownBlock]? {
            let children = Array(paragraph.children)
            guard children.contains(where: { TranscriptMarkdownPicture($0) != nil }) else { return nil }
            var result: [TranscriptMarkdownBlock] = []
            var words: [any Markup] = []
            var pictures: [TranscriptMarkdownPicture] = []
            func flushWords() {
                let content = TranscriptInlineContent(inlines: words, removingEmphasisMarks: isMarked)
                words = []
                guard !content.plainText.allSatisfy(\.isWhitespace) else { return }
                result.append(.paragraph(content))
            }
            for child in children {
                if var picture = TranscriptMarkdownPicture(child) {
                    if isMarked {
                        picture.alt = removingMarks(picture.alt)
                        picture.source = removingMarks(picture.source)
                        picture.title = picture.title.map(removingMarks)
                        picture.link = picture.link.map(removingMarks)
                    }
                    if pictures.isEmpty { flushWords() }
                    pictures.append(picture)
                } else if !pictures.isEmpty, Self.isSpace(child) {
                    continue
                } else {
                    if !pictures.isEmpty { result.append(.pictures(pictures)); pictures = [] }
                    words.append(child)
                }
            }
            if !pictures.isEmpty { result.append(.pictures(pictures)) }
            flushWords()
            return result
        }

        private static func isSpace(_ markup: any Markup) -> Bool {
            switch markup {
            case is SoftBreak, is LineBreak: true
            case let text as Markdown.Text: text.string.allSatisfy(\.isWhitespace)
            default: false
            }
        }

        private func item(_ item: ListItem, depth: Int) -> TranscriptMarkdownListItem {
            TranscriptMarkdownListItem(
                blocks: item.children.flatMap { blocks($0, depth: depth + 1) },
                checked: item.checkbox.map { $0 == .checked }
            )
        }

        private func inline(_ markup: any Markup) -> TranscriptInlineContent {
            TranscriptInlineContent(markup: markup, removingEmphasisMarks: isMarked)
        }

        private func sourceText(_ markup: any Markup) -> String {
            guard let range = markup.range else { return "" }
            let first = max(0, range.lowerBound.line - 1)
            let last = min(lines.count - 1, range.upperBound.line - 1)
            guard first <= last else { return "" }
            return removingMarks((first...last).map { String(lines[$0]) }.joined(separator: "\n"))
        }

        /// `text` without the marks `TranscriptCJKEmphasis` put in the source: whatever part of the source a mark
        /// landed in, code or an address included, reads as written.
        private func removingMarks(_ text: String) -> String {
            isMarked ? TranscriptCJKEmphasis.removingMarks(text) : text
        }

        private func isLoose(_ list: any ListItemContainer) -> Bool {
            let items = Array(list.listItems)
            // cmark's Swift tree does not expose tightness; inspect gaps between direct blocks.
            for item in items where separatedByBlankLine(Array(item.children)) { return true }
            return zip(items, items.dropFirst()).contains { previous, next in
                guard let end = Array(previous.children).last?.range?.upperBound.line,
                      let start = next.range?.lowerBound.line else { return false }
                return hasBlankLine(after: end, before: start)
            }
        }

        private func separatedByBlankLine(_ blocks: [any Markup]) -> Bool {
            zip(blocks, blocks.dropFirst()).contains { previous, next in
                guard let end = previous.range?.upperBound.line,
                      let start = next.range?.lowerBound.line else { return false }
                return hasBlankLine(after: end, before: start)
            }
        }

        private func hasBlankLine(after end: Int, before start: Int) -> Bool {
            guard end < start - 1 else { return false }
            return (end..<start - 1).contains { index in
                lines.indices.contains(index) && lines[index].allSatisfy { $0.isWhitespace || $0 == ">" }
            }
        }

        /// Whether a fenced block's closing fence is there: its last line is a fence of its opening character at least
        /// as long as the opening one, with nothing after it. A block still streaming runs to the end of the text.
        private func isClosedFence(_ code: CodeBlock) -> Bool {
            guard let range = code.range else { return false }
            let first = range.lowerBound.line - 1, last = range.upperBound.line - 1
            guard first < last, lines.indices.contains(first), lines.indices.contains(last) else { return false }
            // Source columns count UTF-8 bytes.
            let opening = lines[first].utf8.dropFirst(max(0, range.lowerBound.column - 1))
            guard let mark = opening.first, mark == UInt8(ascii: "`") || mark == UInt8(ascii: "~") else { return false }
            let length = opening.prefix { $0 == mark }.count
            // A list's indent or a quote's marks come before the fence.
            let space: Set<UInt8> = [UInt8(ascii: " "), UInt8(ascii: "\t")]
            let closing = lines[last].utf8.drop { space.contains($0) || $0 == UInt8(ascii: ">") }
            let run = closing.prefix { $0 == mark }.count
            return run >= length && closing.dropFirst(run).allSatisfy(space.contains)
        }

        private func codeText(_ code: CodeBlock) -> String {
            // cmark removes container markers/indentation and normalizes line endings. Restore
            // the original separators so copying code still preserves mixed LF/CRLF endings.
            var content = code.code.split(separator: "\n", omittingEmptySubsequences: false)
            if code.code.hasSuffix("\n") { content.removeLast() }
            guard let range = code.range else { return content.joined(separator: "\n") }
            let start = range.lowerBound.line - 1
            guard lines.indices.contains(start) else { return content.joined(separator: "\n") }
            let marker = String(decoding: lines[start].utf8.dropFirst(max(0, range.lowerBound.column - 1)), as: UTF8.self)
            let fenced = marker.hasPrefix("```") || marker.hasPrefix("~~~")
            let first = start + (fenced ? 1 : 0)
            return content.enumerated().map { offset, line in
                guard offset < content.count - 1 else { return String(line) }
                let index = first + offset
                let ending = endings.indices.contains(index) && !endings[index].isEmpty ? endings[index] : "\n"
                return String(line) + ending
            }.joined()
        }
    }
}

extension TranscriptMarkdownPicture {
    /// The picture `markup` shows: an image with a source, or a link around one alone.
    init?(_ markup: any Markup) {
        if let image = markup as? Markdown.Image {
            guard let source = image.source?.trimmingCharacters(in: .whitespaces), !source.isEmpty else { return nil }
            self.init(source: source, alt: image.plainText, title: image.title.flatMap { $0.isEmpty ? nil : $0 })
            return
        }
        guard let link = markup as? Markdown.Link, link.childCount == 1, let inner = link.child(at: 0),
              var picture = TranscriptMarkdownPicture(inner) else { return nil }
        picture.link = link.destination.flatMap { $0.isEmpty ? nil : $0 }
        self = picture
    }
}
