import AppKit
import SwiftUI

struct NotePalette: Equatable {
    var text = NSColor.labelColor
    var text2 = NSColor.secondaryLabelColor
    var card = NSColor.quaternaryLabelColor
    var line = NSColor.separatorColor
    var accent = NSColor.controlAccentColor
    var onAccent = NSColor.white
    var scale: CGFloat = 1

    init() {}

    init(_ environment: EnvironmentValues) {
        func ns(_ color: Color) -> NSColor {
            let resolved = color.resolve(in: environment)
            return NSColor(srgbRed: CGFloat(resolved.red), green: CGFloat(resolved.green), blue: CGFloat(resolved.blue),
                           alpha: CGFloat(resolved.opacity))
        }
        text = ns(ParityTheme.text)
        text2 = ns(ParityTheme.text2)
        card = ns(ParityTheme.card)
        line = ns(ParityTheme.strongSeparator)
        accent = ns(ParityTheme.primaryActionFill)
        onAccent = ns(ParityTheme.primaryActionForeground)
        scale = environment.yardletInterfaceScale
    }
}

enum NoteStyler {
    static let body: CGFloat = DesignTypeMetrics.writingBody
    static let title: CGFloat = DesignTypeMetrics.writingTitle
    static let section: CGFloat = DesignTypeMetrics.writingSection
    static let minor: CGFloat = DesignTypeMetrics.writingMinor
    static let code: CGFloat = 13
    static let markerGap: CGFloat = 8
    static let bulletEnd: CGFloat = 9
    static let boxEnd: CGFloat = 16

    struct Reservation: Equatable {
        let location: Int
        let height: CGFloat
    }

    static func style(_ storage: NSTextStorage, lines: [NoteLine], palette: NotePalette, caret: NSRange,
                      hidden: NSRange?, reservations: [Reservation], hiddenRanges: [NSRange] = []) {
        let scale = palette.scale
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(attributes(size: body, weight: .regular, color: palette.text, scale: scale), range: whole)
        let titleIndex = lines.firstIndex { $0.kind != .blank }
        for (index, line) in lines.enumerated() where line.range.length > 0 || line.kind == .blank {
            let isCaretLine = NSLocationInRange(caret.location, line.range) || caret.location == NSMaxRange(line.range)
                || NSIntersectionRange(caret, line.range).length > 0
            let span = NSRange(location: line.range.location, length: min(line.range.length + 1, storage.length - line.range.location))
            switch line.kind {
            case .blank:
                if span.length > 0 { storage.addAttributes(attributes(size: 8, weight: .regular, color: palette.text, scale: scale), range: span) }
            case let .heading(level):
                let size = index == titleIndex ? title : level <= 2 ? section : minor
                storage.addAttributes(attributes(size: size, weight: index == titleIndex ? .bold : .semibold, color: palette.text,
                                                 scale: scale, before: index == titleIndex ? 0 : 8, after: 6), range: span)
                hideMarker(line.marker, in: storage, palette: palette, shows: isCaretLine)
            case .text where index == titleIndex:
                storage.addAttributes(attributes(size: title, weight: .bold, color: palette.text, scale: scale, after: 6), range: span)
            case .bullet, .task:
                let indent = contentIndent(line, in: storage)
                storage.addAttributes(attributes(size: body, weight: .regular, color: palette.text, scale: scale,
                                                 indent: indent), range: span)
                storage.addAttribute(.foregroundColor, value: NSColor.clear, range: line.marker)
                if line.marker.length > 0 {
                    let kern = (indent - markerWidth(line, in: storage)) * scale / CGFloat(line.marker.length)
                    storage.addAttribute(.kern, value: kern, range: line.marker)
                }
                if case .task(isDone: true) = line.kind {
                    let content = NSRange(location: NSMaxRange(line.marker), length: NSMaxRange(line.range) - NSMaxRange(line.marker))
                    storage.addAttributes([.foregroundColor: palette.text2, .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                           .strikethroughColor: palette.text2], range: content)
                }
            case .numbered:
                storage.addAttributes(attributes(size: body, weight: .regular, color: palette.text, scale: scale,
                                                 indent: markerWidth(line, in: storage)), range: span)
                storage.addAttribute(.foregroundColor, value: palette.text2, range: line.marker)
            case .quote:
                storage.addAttribute(.foregroundColor, value: palette.text2, range: span)
                storage.addAttribute(.foregroundColor, value: NSColor.clear, range: line.marker)
            case .fence:
                storage.addAttributes(monospaced(size: 12, color: palette.text2, scale: scale), range: span)
            case .code:
                storage.addAttributes(monospaced(size: code, color: palette.text, scale: scale), range: span)
            case .image:
                if !isCaretLine {
                    storage.addAttributes(attributes(size: 11, weight: .regular, color: palette.text2, scale: scale), range: span)
                }
            case .text:
                break
            }
            if line.kind != .code, line.kind != .fence { styleInline(line.range, in: storage, palette: palette) }
        }
        let allHidden = (hidden.map { [$0] } ?? []) + hiddenRanges
        for range in allHidden where NSMaxRange(range) <= storage.length {
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: range)
            storage.removeAttribute(.strikethroughStyle, range: range)
            storage.removeAttribute(.backgroundColor, range: range)
        }
        for reservation in reservations where reservation.location < storage.length {
            let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: reservation.location, length: 0))
            let style = (storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle)?
                .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.paragraphSpacing = max(style.paragraphSpacing, reservation.height)
            storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
        }
    }

    static func markerWidth(_ line: NoteLine, in storage: NSTextStorage) -> CGFloat {
        width((storage.string as NSString).substring(with: line.marker))
    }

    static func contentIndent(_ line: NoteLine, in storage: NSTextStorage) -> CGFloat {
        guard case .task = line.kind else { return markerWidth(line, in: storage) + markerGap }
        let marker = (storage.string as NSString).substring(with: line.marker)
        return width(String(marker.prefix { $0 == " " || $0 == "\t" })) + width("- ") + markerGap + boxEnd - bulletEnd
    }

    private static func width(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: body)]).width
    }

    private static func hideMarker(_ marker: NSRange, in storage: NSTextStorage, palette: NotePalette, shows: Bool) {
        guard marker.length > 0 else { return }
        if shows {
            storage.addAttribute(.foregroundColor, value: palette.text2, range: marker)
        } else {
            storage.addAttributes([.foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 0.5)], range: marker)
        }
    }

    private static let inlineCode = try? NSRegularExpression(pattern: "`[^`\\n]+`")
    private static let strong = try? NSRegularExpression(pattern: "\\*\\*[^*\\n]+\\*\\*")

    private static func styleInline(_ range: NSRange, in storage: NSTextStorage, palette: NotePalette) {
        let string = storage.string
        strong?.enumerateMatches(in: string, range: range) { match, _, _ in
            guard let match, let font = storage.attribute(.font, at: match.range.location, effectiveRange: nil) as? NSFont else { return }
            storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: match.range)
        }
        inlineCode?.enumerateMatches(in: string, range: range) { match, _, _ in
            guard let match else { return }
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: code * palette.scale, weight: .regular),
                                   .backgroundColor: palette.card], range: match.range)
        }
    }

    static func attributes(size: CGFloat, weight: NSFont.Weight, color: NSColor, scale: CGFloat,
                           before: CGFloat = 0, after: CGFloat = 3, indent: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = size >= section ? 3 * scale : 7 * scale
        style.paragraphSpacingBefore = before * scale
        style.paragraphSpacing = after * scale
        style.headIndent = indent * scale
        return [.font: NSFont.systemFont(ofSize: size * scale, weight: weight), .foregroundColor: color, .paragraphStyle: style]
    }

    private static func monospaced(size: CGFloat, color: NSColor, scale: CGFloat) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4 * scale
        style.firstLineHeadIndent = 14 * scale
        style.headIndent = 14 * scale
        style.tailIndent = -14 * scale
        return [.font: NSFont.monospacedSystemFont(ofSize: size * scale, weight: .regular), .foregroundColor: color,
                .paragraphStyle: style]
    }
}
