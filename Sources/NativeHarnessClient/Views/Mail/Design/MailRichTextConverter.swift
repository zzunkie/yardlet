import AppKit
import Foundation

enum MailRichTextConverter {
    static let inlineImageAttribute = NSAttributedString.Key("YardletMailInlineImage")

    static func bodyFont(scale: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
        var font = NSFont.systemFont(ofSize: 14 * scale, weight: bold ? .bold : .regular)
        if italic {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }

    static func baseParagraphStyle() -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        return style
    }

    static func baseAttributes(scale: CGFloat, textColor: NSColor) -> [NSAttributedString.Key: Any] {
        [
            .font: bodyFont(scale: scale),
            .foregroundColor: textColor,
            .paragraphStyle: baseParagraphStyle(),
        ]
    }

    static func isBold(_ font: NSFont) -> Bool {
        NSFontManager.shared.traits(of: font).contains(.boldFontMask)
    }

    static func isItalic(_ font: NSFont) -> Bool {
        NSFontManager.shared.traits(of: font).contains(.italicFontMask)
    }

    static func normalizePastedAttributedString(_ raw: NSAttributedString, scale: CGFloat,
                                                textColor: NSColor, linkColor: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let fullRange = NSRange(location: 0, length: raw.length)
        raw.enumerateAttributes(in: fullRange, options: []) { attributes, range, _ in
            let piece = (raw.string as NSString).substring(with: range)
            guard !piece.isEmpty else { return }
            let sourceFont = attributes[.font] as? NSFont
            let bold = sourceFont.map(Self.isBold) ?? false
            let italic = sourceFont.map(Self.isItalic) ?? false
            var clean: [NSAttributedString.Key: Any] = [
                .font: bodyFont(scale: scale, bold: bold, italic: italic),
                .foregroundColor: textColor,
            ]
            let paragraph = baseParagraphStyle()
            if let existing = attributes[.paragraphStyle] as? NSParagraphStyle, !existing.textLists.isEmpty {
                paragraph.textLists = existing.textLists
                paragraph.headIndent = 20
                paragraph.firstLineHeadIndent = 8
            }
            clean[.paragraphStyle] = paragraph
            if let rawLink = attributes[.link] {
                let rawString: String? = (rawLink as? URL)?.absoluteString ?? (rawLink as? String)
                if let rawString, let safe = MailRichText.sanitizedLinkURL(rawString) {
                    clean[.link] = safe
                    clean[.foregroundColor] = linkColor
                    clean[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            result.append(NSAttributedString(string: piece, attributes: clean))
        }
        return result
    }

    static func normalizedFromPasteboard(_ pasteboard: NSPasteboard, plainOnly: Bool, scale: CGFloat,
                                         textColor: NSColor, linkColor: NSColor) -> NSAttributedString? {
        if plainOnly {
            guard let text = pasteboard.string(forType: .string) else { return nil }
            return NSAttributedString(string: text, attributes: baseAttributes(scale: scale, textColor: textColor))
        }
        if let html = pasteboard.string(forType: .html), !html.isEmpty {
            let safeHTML = MailRichText.normalizePastedHTML(html)
            let wrapped = "<html><head><meta charset=\"utf-8\"></head><body>\(safeHTML)</body></html>"
            if let data = wrapped.data(using: .utf8),
               let parsed = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.html,
                          .characterEncoding: String.Encoding.utf8.rawValue],
                documentAttributes: nil
               ) {
                return normalizePastedAttributedString(parsed, scale: scale, textColor: textColor, linkColor: linkColor)
            }
        }
        if let rtfData = pasteboard.data(forType: .rtf),
           let parsed = try? NSAttributedString(data: rtfData, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                documentAttributes: nil) {
            return normalizePastedAttributedString(parsed, scale: scale, textColor: textColor, linkColor: linkColor)
        }
        guard let text = pasteboard.string(forType: .string) else { return nil }
        return NSAttributedString(string: text, attributes: baseAttributes(scale: scale, textColor: textColor))
    }

    static func inlineAttachment(for image: MailInlineImage, maxWidth: CGFloat = 420) -> NSAttributedString {
        let attachment = NSTextAttachment()
        if let nsImage = NSImage(contentsOf: image.fileURL) {
            let width = min(maxWidth, max(48, nsImage.size.width))
            let height = nsImage.size.width > 0 ? max(32, width * nsImage.size.height / nsImage.size.width) : 120
            attachment.bounds = CGRect(x: 0, y: -4, width: width, height: min(300, height))
            attachment.image = nsImage
        }
        let attributed = NSMutableAttributedString(attachment: attachment)
        attributed.addAttribute(inlineImageAttribute, value: image, range: NSRange(location: 0, length: attributed.length))
        return attributed
    }

    static func attributedString(from composition: MailComposition, scale: CGFloat,
                                 textColor: NSColor, linkColor: NSColor) -> NSAttributedString {
        if let html = composition.htmlBody, !html.isEmpty {
            let safeHTML = MailRichText.sanitizeHTML(html)
            let wrapped = "<html><head><meta charset=\"utf-8\"></head><body>\(safeHTML)</body></html>"
            if let data = wrapped.data(using: .utf8),
               let parsed = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.html,
                          .characterEncoding: String.Encoding.utf8.rawValue],
                documentAttributes: nil
               ) {
                let normalized = NSMutableAttributedString(
                    attributedString: normalizePastedAttributedString(parsed, scale: scale, textColor: textColor, linkColor: linkColor)
                )
                for image in composition.inlineImages {
                    normalized.append(NSAttributedString(string: "\n", attributes: baseAttributes(scale: scale, textColor: textColor)))
                    normalized.append(inlineAttachment(for: image))
                }
                return normalized
            }
        }
        let result = NSMutableAttributedString(
            string: composition.body,
            attributes: baseAttributes(scale: scale, textColor: textColor)
        )
        for image in composition.inlineImages {
            result.append(NSAttributedString(string: "\n", attributes: baseAttributes(scale: scale, textColor: textColor)))
            result.append(inlineAttachment(for: image))
        }
        return result
    }

    static func export(_ attributed: NSAttributedString) -> (plain: String, html: String?, inlineImages: [MailInlineImage]) {
        guard attributed.length > 0 else { return ("", nil, []) }
        let nsString = attributed.string as NSString
        var plainLines: [String] = []
        var htmlParts: [String] = []
        var images: [MailInlineImage] = []
        var seenCIDs: Set<String> = []
        var openListTag: String?
        var listIndex = 0
        var hasFormatting = false

        func closeList() {
            if let tag = openListTag {
                htmlParts.append("</\(tag)>")
                openListTag = nil
                listIndex = 0
            }
        }

        var location = 0
        while location <= nsString.length {
            let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
            let contentLength: Int
            if lineRange.length > 0 {
                let lastChar = nsString.character(at: NSMaxRange(lineRange) - 1)
                if lastChar == 0x0A {
                    contentLength = lineRange.length - 1
                } else {
                    contentLength = lineRange.length
                }
            } else {
                contentLength = 0
            }
            let contentRange = NSRange(location: lineRange.location, length: contentLength)
            let linePlainRaw = nsString.substring(with: contentRange)

            let paragraph = contentRange.length > 0
                ? attributed.attribute(.paragraphStyle, at: contentRange.location, effectiveRange: nil) as? NSParagraphStyle
                : nil
            let listKind = Self.listTag(for: paragraph, lineText: linePlainRaw)
            if listKind != nil { hasFormatting = true }

            var lineHTML = ""
            var linePlain = ""
            if contentRange.length > 0 {
                attributed.enumerateAttributes(in: contentRange, options: []) { attributes, runRange, _ in
                    if let image = attributes[inlineImageAttribute] as? MailInlineImage {
                        hasFormatting = true
                        if seenCIDs.insert(image.contentID).inserted { images.append(image) }
                        lineHTML += "<img src=\"cid:\(MailRichText.escapedAttribute(image.contentID))\" alt=\"\(MailRichText.escapedAttribute(image.filename))\">"
                        return
                    }
                    let raw = nsString.substring(with: runRange)
                        .replacingOccurrences(of: "\u{FFFC}", with: "")
                    guard !raw.isEmpty else { return }
                    linePlain += raw
                    var chunk = MailRichText.escapedHTML(raw)
                    let font = attributes[.font] as? NSFont
                    let bold = font.map(Self.isBold) ?? false
                    let italic = font.map(Self.isItalic) ?? false
                    if bold {
                        hasFormatting = true
                        chunk = "<b>\(chunk)</b>"
                    }
                    if italic {
                        hasFormatting = true
                        chunk = "<i>\(chunk)</i>"
                    }
                    if let rawLink = attributes[.link] {
                        let href: String? = (rawLink as? URL)?.absoluteString ?? (rawLink as? String)
                        if let href, let safe = MailRichText.sanitizedLinkURL(href) {
                            hasFormatting = true
                            chunk = "<a href=\"\(MailRichText.escapedAttribute(safe.absoluteString))\">\(chunk)</a>"
                        }
                    }
                    lineHTML += chunk
                }
            }

            if let listKind {
                if openListTag != listKind {
                    closeList()
                    htmlParts.append("<\(listKind)>")
                    openListTag = listKind
                    listIndex = 0
                }
                listIndex += 1
                let strippedPlain = Self.strippingListPrefix(linePlain, tag: listKind)
                let strippedHTML = Self.strippingListPrefix(lineHTML, tag: listKind)
                plainLines.append(listKind == "ol" ? "\(listIndex). \(strippedPlain)" : "• \(strippedPlain)")
                htmlParts.append("<li>\(strippedHTML.isEmpty ? "<br>" : strippedHTML)</li>")
            } else {
                closeList()
                plainLines.append(linePlain)
                if linePlain.hasPrefix("> ") {
                    let inner = lineHTML.hasPrefix("&gt; ") ? String(lineHTML.dropFirst(5)) : lineHTML
                    htmlParts.append("<blockquote>\(inner)</blockquote>")
                } else if lineHTML.isEmpty {
                    htmlParts.append("<p><br></p>")
                } else {
                    htmlParts.append("<p>\(lineHTML)</p>")
                }
            }

            let next = NSMaxRange(lineRange)
            if next == nsString.length {
                if lineRange.length > 0, nsString.character(at: nsString.length - 1) == 0x0A {
                    closeList()
                    plainLines.append("")
                    htmlParts.append("<p><br></p>")
                }
                break
            }
            location = next
        }
        closeList()
        let plain = plainLines.joined(separator: "\n")
        let html = htmlParts.isEmpty ? nil : MailRichText.sanitizeHTML(htmlParts.joined())
        return (plain, hasFormatting || html != nil ? html : nil, images)
    }

    private static func listTag(for paragraph: NSParagraphStyle?, lineText: String) -> String? {
        if let list = paragraph?.textLists.last {
            return list.markerFormat == .decimal ? "ol" : "ul"
        }
        if lineText.hasPrefix("• ") { return "ul" }
        if lineText.range(of: #"^\d+\.\s+"#, options: .regularExpression) != nil { return "ol" }
        return nil
    }

    private static func strippingListPrefix(_ text: String, tag: String) -> String {
        if tag == "ul", text.hasPrefix("• ") { return String(text.dropFirst(2)) }
        if tag == "ol", let match = text.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
            return String(text[match.upperBound...])
        }
        return text
    }
}
