import AppKit
import SwiftUI

extension TranscriptMarkdownBlock {
    var isProse: Bool {
        switch self {
        case .paragraph, .heading, .code, .divider: true
        case let .unorderedList(items, _), let .orderedList(_, items, _):
            items.allSatisfy { $0.blocks.allSatisfy(\.isProse) }
        case let .blockQuote(blocks): blocks.allSatisfy(\.isProse)
        case .table, .pictures, .suggestedTask, .details, .reviewComments, .visualization, .mermaid, .questions: false
        }
    }
}

struct TranscriptProseBlock: Equatable {
    let block: TranscriptMarkdownBlock
    let path: [Int]
}

struct TranscriptProseStyle: Equatable {
    var scale: CGFloat = 1
    var isDark = false
    var workspaceURL: URL?
    var codeFont = YardletCodeFont.standard
    var uiFont = InterfaceFont.system
    var text: ThemeRGB?
    var secondaryText: ThemeRGB?
    var codeCard: ConversationCodeCard?
}

extension NSAttributedString.Key {
    static let transcriptCopyText = NSAttributedString.Key("YardletTranscriptCopyText")
    static let transcriptDecoration = NSAttributedString.Key("YardletTranscriptDecoration")
}

enum TranscriptProseMetrics {
    static let codeHeaderHeight: CGFloat = 35
    static let codePadding: CGFloat = 12
    static let codeFooterHeight: CGFloat = 35
    static let codeCornerRadius: CGFloat = 9
    static let quoteIndent: CGFloat = 13
    static let quoteBarWidth: CGFloat = 3
    static let listMarkerSpacing: CGFloat = 9
}

final class TranscriptProseDecoration: NSObject {
    struct QuoteBar: Equatable {
        let x: CGFloat
        var startsHere: Bool
        var endsHere: Bool
    }

    struct Code: Equatable {
        let language: String
        let isTruncated: Bool
        var card: ConversationCodeCard?
    }

    let indent: CGFloat
    var quoteBars: [QuoteBar] = []
    var code: Code?
    var isRule = false

    init(indent: CGFloat) {
        self.indent = indent
    }

    var isEmpty: Bool { quoteBars.isEmpty && code == nil && !isRule }
}

struct TranscriptProsePiece {
    struct Segment {
        let key: ConversationFindSegmentKey
        let range: NSRange
        let text: String
    }

    struct CodeBlock {
        let range: NSRange
        let language: String?
        let path: [Int]
        let isTruncated: Bool
    }

    let text: NSAttributedString
    let segments: [Segment]
    let codeBlocks: [CodeBlock]
    var leadingInset: CGFloat = 0
    let trailingInset: CGFloat
}

@MainActor
struct TranscriptProseBuilder {
    let style: TranscriptProseStyle
    var listItems: ListItems? = nil

    fileprivate struct Context: Equatable {
        var indent: CGFloat = 0
        var color: NSColor = .labelColor
        var listDepth = 0
        var marker: Marker?
    }

    fileprivate struct Marker: Equatable {
        let text: String
        let start: CGFloat
        let contentIndent: CGFloat
        let copyText: String
    }

    fileprivate struct Paragraph {
        let text: NSMutableAttributedString
        let style: NSMutableParagraphStyle
        let decoration: TranscriptProseDecoration

        func copy() -> Paragraph {
            Paragraph(text: NSMutableAttributedString(attributedString: text),
                      style: style.mutableCopy() as! NSMutableParagraphStyle, decoration: decoration)
        }
    }

    private final class Output {
        var paragraphs: [Paragraph] = []
        var segments: [(key: ConversationFindSegmentKey, paragraph: Int, range: NSRange, text: String)] = []
        var codeBlocks: [(paragraph: Int, language: String?, path: [Int], isTruncated: Bool)] = []

        func append(_ item: ListItems.Item) {
            let first = paragraphs.count
            paragraphs += item.paragraphs.map { $0.copy() }
            segments += item.segments.map { ($0.key, $0.paragraph + first, $0.range, $0.text) }
            codeBlocks += item.codeBlocks.map { ($0.paragraph + first, $0.language, $0.path, $0.isTruncated) }
        }
    }

    final class ListItems {
        fileprivate struct Item {
            let item: TranscriptMarkdownListItem
            let context: Context
            let spacing: CGFloat
            let paragraphs: [Paragraph]
            let segments: [(key: ConversationFindSegmentKey, paragraph: Int, range: NSRange, text: String)]
            let codeBlocks: [(paragraph: Int, language: String?, path: [Int], isTruncated: Bool)]
        }

        private var earlier: [[Int]: Item] = [:]
        private var built: [[Int]: Item] = [:]
        fileprivate var markerWidths: [String: CGFloat] = [:]

        init() {}

        func begin() {
            earlier = built
            built = [:]
        }

        fileprivate func item(at path: [Int], _ item: TranscriptMarkdownListItem, context: Context,
                              spacing: CGFloat) -> Item? {
            guard let kept = earlier[path], kept.spacing == spacing, kept.context == context, kept.item == item
            else { return nil }
            built[path] = kept
            return kept
        }

        fileprivate func keep(_ item: Item, at path: [Int]) {
            built[path] = item
        }
    }

    var bodySize: CGFloat { 14 * style.scale }
    var codeSize: CGFloat { style.codeFont.size(12.5, scale: style.scale) }

    private func font(size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false,
                      monospaced: Bool = false) -> NSFont {
        var font = monospaced
            ? style.codeFont.nsFont(ofSize: size, weight: weight)
            : style.uiFont.font(size: size, weight: weight)
        if italic {
            let descriptor = font.fontDescriptor.withSymbolicTraits(.italic)
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        return font
    }

    private struct MarkerFontKey: Hashable {
        let font: InterfaceFont
        let size: CGFloat
    }

    private static var markerFonts: [MarkerFontKey: NSFont] = [:]

    private func markerFont() -> NSFont {
        let key = MarkerFontKey(font: style.uiFont, size: bodySize)
        if let font = Self.markerFonts[key] { return font }
        let base = style.uiFont.font(size: bodySize)
        let descriptor = base.fontDescriptor.addingAttributes([
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]
        ])
        let font = NSFont(descriptor: descriptor, size: bodySize) ?? base
        Self.markerFonts[key] = font
        return font
    }

    func piece(_ block: TranscriptProseBlock, isFirst: Bool, isLast: Bool) -> TranscriptProsePiece {
        let output = Output()
        append(block.block, path: block.path, context: Context(color: style.text?.nsColor ?? .labelColor),
               spacingAfter: isLast ? 0 : ParityTheme.proseBlockSpacing, into: output)
        let leading = ParityTheme.proseLineSpacing * style.scale
        for (index, paragraph) in output.paragraphs.enumerated() {
            if !(isLast && index == output.paragraphs.count - 1) {
                paragraph.style.paragraphSpacing = max(0, paragraph.style.paragraphSpacing - leading)
            }
            if !(isFirst && index == 0) {
                paragraph.style.paragraphSpacingBefore += max(0, leading - paragraph.style.lineSpacing)
            }
        }
        var leadingInset: CGFloat = 0
        if isFirst, let first = output.paragraphs.first, first.decoration.code != nil {
            leadingInset = first.style.paragraphSpacingBefore
            first.style.paragraphSpacingBefore = 0
        }
        let text = NSMutableAttributedString()
        var offsets: [Int] = []
        for (index, paragraph) in output.paragraphs.enumerated() {
            offsets.append(text.length)
            let range = NSRange(location: 0, length: paragraph.text.length)
            paragraph.text.addAttribute(.paragraphStyle, value: paragraph.style, range: range)
            if !paragraph.decoration.isEmpty, paragraph.text.length > 0 {
                paragraph.text.addAttribute(.transcriptDecoration, value: paragraph.decoration,
                                            range: NSRange(location: 0, length: 1))
            }
            text.append(paragraph.text)
            if !isLast || index < output.paragraphs.count - 1 {
                var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: paragraph.style, .font: font(size: bodySize)]
                if index == output.paragraphs.count - 1 { attributes[.transcriptCopyText] = "\n\n" }
                text.append(NSAttributedString(string: "\n", attributes: attributes))
            }
        }
        let segments = output.segments.map { segment in
            TranscriptProsePiece.Segment(
                key: segment.key,
                range: NSRange(location: offsets[segment.paragraph] + segment.range.location, length: segment.range.length),
                text: segment.text)
        }
        let codeBlocks = output.codeBlocks.map { code in
            TranscriptProsePiece.CodeBlock(
                range: NSRange(location: offsets[code.paragraph], length: output.paragraphs[code.paragraph].text.length),
                language: code.language, path: code.path, isTruncated: code.isTruncated)
        }
        var trailingInset: CGFloat = 0
        if isLast, let last = output.paragraphs.last, let code = last.decoration.code {
            trailingInset = TranscriptProseMetrics.codePadding + (code.isTruncated ? TranscriptProseMetrics.codeFooterHeight : 0)
        }
        return TranscriptProsePiece(text: text, segments: segments, codeBlocks: codeBlocks, leadingInset: leadingInset,
                                    trailingInset: trailingInset)
    }

    private func append(_ block: TranscriptMarkdownBlock, path: [Int], context: Context, spacingAfter: CGFloat,
                        into output: Output) {
        switch block {
        case let .paragraph(text):
            inline(text, size: bodySize, weight: .regular, path: path, context: context, spacingAfter: spacingAfter,
                   into: output)

        case let .heading(level, text):
            let (size, weight): (CGFloat, NSFont.Weight) = switch level {
            case 1: (17, .semibold)
            case 2: (15, .semibold)
            case 3: (13, .bold)
            default: (13, .semibold)
            }
            inline(text, size: size * style.scale, weight: weight, path: path, context: context,
                   spacingAfter: spacingAfter, spacingBefore: level <= 2 ? 3 : 0, into: output)

        case let .unorderedList(items, isLoose):
            list(items, start: nil, isLoose: isLoose, path: path, context: context, spacingAfter: spacingAfter,
                 into: output)

        case let .orderedList(start, items, isLoose):
            list(items, start: start, isLoose: isLoose, path: path, context: context, spacingAfter: spacingAfter,
                 into: output)

        case let .blockQuote(blocks):
            var inner = context
            inner.indent += TranscriptProseMetrics.quoteIndent
            inner.color = style.secondaryText?.nsColor ?? style.text?.nsColor.withAlphaComponent(0.70) ?? .secondaryLabelColor
            let first = output.paragraphs.count
            if blocks.isEmpty {
                emptyParagraph(context: inner, spacingAfter: spacingAfter, into: output)
            }
            for (index, child) in blocks.enumerated() {
                append(child, path: path + [index], context: inner,
                       spacingAfter: index == blocks.count - 1 ? spacingAfter : ParityTheme.proseBlockSpacing,
                       into: output)
                inner.marker = nil
            }
            let end = output.paragraphs.count
            for index in first..<end {
                output.paragraphs[index].decoration.quoteBars.append(.init(
                    x: context.indent, startsHere: index == first, endsHere: index == end - 1))
            }

        case let .code(language, text):
            if context.marker != nil { markerParagraph(context: context, into: output) }
            code(language: language, text: text, path: path, context: context, spacingAfter: spacingAfter,
                 into: output)

        case .divider:
            if context.marker != nil { markerParagraph(context: context, into: output) }
            rule(context: context, spacingAfter: spacingAfter, into: output)

        case .table, .pictures, .suggestedTask, .details, .reviewComments, .visualization, .mermaid, .questions:
            break
        }
    }

    private func paragraphStyle(context: Context, spacingAfter: CGFloat, spacingBefore: CGFloat = 0,
                                lineSpacing: CGFloat? = nil) -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakStrategy = .standard
        paragraph.lineSpacing = lineSpacing ?? ParityTheme.proseLineSpacing * style.scale
        paragraph.paragraphSpacing = spacingAfter
        paragraph.paragraphSpacingBefore = spacingBefore
        paragraph.firstLineHeadIndent = context.indent
        paragraph.headIndent = context.indent
        return paragraph
    }

    private func inline(_ content: TranscriptInlineContent, size: CGFloat, weight: NSFont.Weight, path: [Int], context: Context,
                        spacingAfter: CGFloat, spacingBefore: CGFloat = 0, into output: Output) {
        let text = NSMutableAttributedString()
        let paragraph = paragraphStyle(context: context, spacingAfter: spacingAfter, spacingBefore: spacingBefore)
        if let marker = context.marker {
            text.append(markerText(marker))
            paragraph.firstLineHeadIndent = marker.start
            paragraph.headIndent = marker.contentIndent
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: marker.contentIndent)]
        }
        let start = text.length
        let resolved = content.resolved(relativeTo: style.workspaceURL)
        for run in resolved.runs {
            let intent = run.inlinePresentationIntent ?? []
            let runFont = font(size: size, weight: intent.contains(.stronglyEmphasized) ? .bold : weight,
                               italic: intent.contains(.emphasized), monospaced: intent.contains(.code))
            var attributes: [NSAttributedString.Key: Any] = [.font: runFont, .foregroundColor: context.color]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            let characters = String(resolved[run.range].characters).replacingOccurrences(of: "\n", with: "\u{2028}")
            text.append(NSAttributedString(string: characters, attributes: attributes))
        }
        let index = output.paragraphs.count
        output.paragraphs.append(Paragraph(text: text, style: paragraph,
                                           decoration: TranscriptProseDecoration(indent: context.indent)))
        output.segments.append((.block(path), index, NSRange(location: start, length: text.length - start),
                                content.plainText))
    }

    private func markerText(_ marker: Marker) -> NSAttributedString {
        NSAttributedString(string: marker.text + "\t", attributes: [
            .font: markerFont(), .foregroundColor: style.secondaryText?.nsColor ?? NSColor.secondaryLabelColor,
            .transcriptCopyText: marker.copyText
        ])
    }

    private func markerParagraph(context: Context, into output: Output) {
        guard let marker = context.marker else { return }
        let paragraph = paragraphStyle(context: context, spacingAfter: 0)
        paragraph.firstLineHeadIndent = marker.start
        paragraph.headIndent = marker.contentIndent
        output.paragraphs.append(Paragraph(text: NSMutableAttributedString(attributedString: markerText(marker)),
                                           style: paragraph, decoration: TranscriptProseDecoration(indent: context.indent)))
    }

    private func emptyParagraph(context: Context, spacingAfter: CGFloat, into output: Output) {
        if context.marker != nil {
            markerParagraph(context: context, into: output)
            output.paragraphs[output.paragraphs.count - 1].style.paragraphSpacing = spacingAfter
            return
        }
        output.paragraphs.append(Paragraph(
            text: NSMutableAttributedString(string: "", attributes: [.font: font(size: bodySize)]),
            style: paragraphStyle(context: context, spacingAfter: spacingAfter),
            decoration: TranscriptProseDecoration(indent: context.indent)))
    }

    private func list(_ items: [TranscriptMarkdownListItem], start: Int?, isLoose: Bool, path: [Int],
                      context: Context, spacingAfter: CGFloat, into output: Output) {
        let markers = items.enumerated().map { offset, item in
            item.checked.map { $0 ? "☑" : "☐" } ?? start.map { "\($0 + offset)." } ?? "•"
        }
        let markerFont = markerFont()
        let widths = markers.map { marker in
            if let width = listItems?.markerWidths[marker] { return width }
            let width = (marker as NSString).size(withAttributes: [.font: markerFont]).width
            listItems?.markerWidths[marker] = width
            return width
        }
        let column = widths.max() ?? 0
        let contentIndent = context.indent + ceil(column) + TranscriptProseMetrics.listMarkerSpacing
        let itemSpacing = (isLoose ? 15 : 10) * style.scale
        let kept = path.count == 1 ? listItems : nil
        for (offset, item) in items.enumerated() {
            let spacing = offset == items.count - 1 ? spacingAfter : itemSpacing
            var inner = context
            inner.indent = contentIndent
            inner.listDepth += 1
            inner.marker = Marker(
                text: markers[offset], start: context.indent + ceil(column) - widths[offset], contentIndent: contentIndent,
                copyText: String(repeating: "  ", count: context.listDepth) + markers[offset] + " ")
            let itemPath = path + [offset]
            if let built = kept?.item(at: itemPath, item, context: inner, spacing: spacing) {
                output.append(built)
                continue
            }
            let first = (paragraph: output.paragraphs.count, segment: output.segments.count, code: output.codeBlocks.count)
            let marker = inner
            if item.blocks.isEmpty {
                emptyParagraph(context: inner, spacingAfter: spacing, into: output)
            }
            for (index, child) in item.blocks.enumerated() {
                append(child, path: itemPath + [index], context: inner,
                       spacingAfter: index == item.blocks.count - 1 ? spacing : ParityTheme.proseBlockSpacing,
                       into: output)
                inner.marker = nil
            }
            kept?.keep(ListItems.Item(
                item: item, context: marker, spacing: spacing,
                paragraphs: output.paragraphs[first.paragraph...].map { $0.copy() },
                segments: output.segments[first.segment...].map { ($0.key, $0.paragraph - first.paragraph, $0.range, $0.text) },
                codeBlocks: output.codeBlocks[first.code...].map {
                    ($0.paragraph - first.paragraph, $0.language, $0.path, $0.isTruncated)
                }
            ), at: itemPath)
        }
    }

    private func code(language: String?, text: String, path: [Int], context: Context, spacingAfter: CGFloat,
                      into output: Output) {
        let window = TranscriptCodeWindow(text)
        let code = TranscriptCodeBlock.highlightedText(window.text, language: language, isDark: style.isDark,
                                                        comment: style.codeCard?.label.nsColor)
        let range = NSRange(location: 0, length: code.length)
        code.addAttribute(.font, value: font(size: codeSize, monospaced: true), range: range)
        code.enumerateAttribute(.foregroundColor, in: range) { value, run, _ in
            if value == nil { code.addAttribute(.foregroundColor, value: style.text?.nsColor ?? NSColor.labelColor, range: run) }
        }
        code.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", options: [], range: range)
        if code.length == 0 {
            code.append(NSAttributedString(string: " ", attributes: [
                .font: font(size: codeSize, monospaced: true), .transcriptCopyText: ""
            ]))
        }
        let inset = context.indent + TranscriptProseMetrics.codePadding
        let paragraph = paragraphStyle(
            context: context,
            spacingAfter: TranscriptProseMetrics.codePadding
                + (window.isTruncated ? TranscriptProseMetrics.codeFooterHeight : 0) + spacingAfter,
            spacingBefore: TranscriptProseMetrics.codeHeaderHeight + TranscriptProseMetrics.codePadding,
            lineSpacing: 0)
        paragraph.firstLineHeadIndent = inset
        paragraph.headIndent = inset
        paragraph.tailIndent = -TranscriptProseMetrics.codePadding
        let decoration = TranscriptProseDecoration(indent: context.indent)
        decoration.code = .init(language: language ?? L10n.string("Code"), isTruncated: window.isTruncated,
                                card: style.codeCard)
        let index = output.paragraphs.count
        output.paragraphs.append(Paragraph(text: code, style: paragraph, decoration: decoration))
        output.segments.append((.block(path), index, NSRange(location: 0, length: window.text.utf16.count), window.text))
        output.codeBlocks.append((index, language, path, window.isTruncated))
    }

    private func rule(context: Context, spacingAfter: CGFloat, into output: Output) {
        let paragraph = paragraphStyle(context: context, spacingAfter: spacingAfter, lineSpacing: 0)
        paragraph.minimumLineHeight = 1
        paragraph.maximumLineHeight = 1
        let decoration = TranscriptProseDecoration(indent: context.indent)
        decoration.isRule = true
        output.paragraphs.append(Paragraph(
            text: NSMutableAttributedString(string: "\u{00A0}", attributes: [
                .font: NSFont.systemFont(ofSize: 1), .transcriptCopyText: ""
            ]),
            style: paragraph, decoration: decoration))
    }
}
