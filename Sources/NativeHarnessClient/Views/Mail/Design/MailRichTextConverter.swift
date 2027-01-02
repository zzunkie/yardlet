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
                .paragraphStyle: baseParagraphStyle(),
            ]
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
            let parsed = parseSafeHTML(safeHTML, inlineImages: [], scale: scale,
                                       textColor: textColor, linkColor: linkColor)
            if parsed.length > 0 { return parsed }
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
            return parseSafeHTML(safeHTML, inlineImages: composition.inlineImages, scale: scale,
                                 textColor: textColor, linkColor: linkColor)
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

    static func parseSafeHTML(_ html: String, inlineImages: [MailInlineImage], scale: CGFloat,
                              textColor: NSColor, linkColor: NSColor) -> NSAttributedString {
        let base = baseAttributes(scale: scale, textColor: textColor)
        let imagesByCID = Dictionary(
            inlineImages.map { (MailPictures.name($0.contentID), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var usedCIDs: Set<String> = []
        var lines: [NSMutableAttributedString] = []
        var currentLine: NSMutableAttributedString?
        var boldDepth = 0
        var italicDepth = 0
        var linkStack: [URL?] = []
        var blockquoteDepth = 0
        var listStack: [(ordered: Bool, count: Int)] = []
        var pendingListPrefixStrip: String?
        var handledEmptyBreak = false

        func ensureLine() -> NSMutableAttributedString {
            if let existing = currentLine { return existing }
            let line = NSMutableAttributedString()
            if blockquoteDepth > 0 {
                let prefix = String(repeating: "> ", count: blockquoteDepth)
                line.append(NSAttributedString(string: prefix, attributes: base))
            }
            currentLine = line
            return line
        }

        func flushLine() {
            if let line = currentLine {
                lines.append(line)
                currentLine = nil
            }
            pendingListPrefixStrip = nil
        }

        func currentAttributes() -> [NSAttributedString.Key: Any] {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: bodyFont(scale: scale, bold: boldDepth > 0, italic: italicDepth > 0),
                .foregroundColor: textColor,
                .paragraphStyle: baseParagraphStyle(),
            ]
            if let url = linkStack.compactMap({ $0 }).last {
                attrs[.link] = url
                attrs[.foregroundColor] = linkColor
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            return attrs
        }

        func appendText(_ raw: String) {
            let decoded = decodeEntities(raw)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            guard !decoded.isEmpty else { return }
            let normalized = decoded.replacingOccurrences(of: "\n", with: " ")
            if currentLine == nil, normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return
            }
            var text = normalized
            if let listKind = pendingListPrefixStrip {
                let stripped = Self.strippingListPrefix(text.trimmingCharacters(in: .whitespaces), tag: listKind)
                text = stripped
                pendingListPrefixStrip = nil
            }
            guard !text.isEmpty else { return }
            handledEmptyBreak = false
            ensureLine().append(NSAttributedString(string: text, attributes: currentAttributes()))
        }

        var cursor = html.startIndex
        while cursor < html.endIndex {
            if let lt = html[cursor...].firstIndex(of: "<") {
                if lt > cursor {
                    appendText(String(html[cursor..<lt]))
                }
                guard let gt = html[lt...].firstIndex(of: ">") else {
                    appendText(String(html[lt...]))
                    break
                }
                let rawTag = String(html[html.index(after: lt)..<gt]).trimmingCharacters(in: .whitespacesAndNewlines)
                cursor = html.index(after: gt)
                guard !rawTag.isEmpty else { continue }
                let isClosing = rawTag.hasPrefix("/")
                let body = isClosing ? String(rawTag.dropFirst()).trimmingCharacters(in: .whitespaces) : rawTag
                let nameEnd = body.firstIndex { $0.isWhitespace || $0 == "/" } ?? body.endIndex
                let tagName = String(body[..<nameEnd]).lowercased()
                let attrsText = String(body[nameEnd...])

                if isClosing {
                    switch tagName {
                    case "b", "strong":
                        boldDepth = max(0, boldDepth - 1)
                    case "i", "em":
                        italicDepth = max(0, italicDepth - 1)
                    case "a":
                        if !linkStack.isEmpty { linkStack.removeLast() }
                    case "blockquote":
                        flushLine()
                        blockquoteDepth = max(0, blockquoteDepth - 1)
                        handledEmptyBreak = false
                    case "ul", "ol":
                        flushLine()
                        if !listStack.isEmpty { listStack.removeLast() }
                        handledEmptyBreak = false
                    case "li":
                        if currentLine != nil {
                            flushLine()
                        } else if !handledEmptyBreak {
                            lines.append(NSMutableAttributedString())
                        }
                        handledEmptyBreak = false
                    case "p", "div", "h1", "h2", "h3", "h4", "h5", "h6":
                        if currentLine != nil {
                            flushLine()
                        }
                        handledEmptyBreak = false
                    default:
                        break
                    }
                } else {
                    switch tagName {
                    case "b", "strong":
                        boldDepth += 1
                    case "i", "em":
                        italicDepth += 1
                    case "a":
                        let href = extractAttribute("href", from: attrsText)
                        let url = href.flatMap(MailRichText.sanitizedLinkURL)
                        linkStack.append(url)
                    case "blockquote":
                        flushLine()
                        blockquoteDepth += 1
                        handledEmptyBreak = false
                    case "ul":
                        flushLine()
                        listStack.append((ordered: false, count: 0))
                        handledEmptyBreak = false
                    case "ol":
                        flushLine()
                        listStack.append((ordered: true, count: 0))
                        handledEmptyBreak = false
                    case "li":
                        flushLine()
                        let ordered: Bool
                        let index: Int
                        if !listStack.isEmpty {
                            listStack[listStack.count - 1].count += 1
                            ordered = listStack[listStack.count - 1].ordered
                            index = listStack[listStack.count - 1].count
                        } else {
                            ordered = false
                            index = 1
                        }
                        let prefix = ordered ? "\(index). " : "• "
                        ensureLine().append(NSAttributedString(string: prefix, attributes: base))
                        pendingListPrefixStrip = ordered ? "ol" : "ul"
                        handledEmptyBreak = false
                    case "p", "div", "h1", "h2", "h3", "h4", "h5", "h6":
                        flushLine()
                        handledEmptyBreak = false
                    case "br":
                        if let line = currentLine {
                            lines.append(line)
                            currentLine = nil
                            handledEmptyBreak = false
                        } else {
                            let empty = NSMutableAttributedString()
                            if blockquoteDepth > 0 {
                                let prefix = String(repeating: "> ", count: blockquoteDepth)
                                empty.append(NSAttributedString(string: prefix, attributes: base))
                            }
                            lines.append(empty)
                            handledEmptyBreak = true
                        }
                    case "img":
                        if let src = extractAttribute("src", from: attrsText),
                           src.lowercased().hasPrefix("cid:") {
                            let cid = MailPictures.name(String(src.dropFirst(4)))
                            if let image = imagesByCID[cid] {
                                usedCIDs.insert(cid)
                                handledEmptyBreak = false
                                ensureLine().append(inlineAttachment(for: image))
                            }
                        }
                    default:
                        break
                    }
                }
            } else {
                appendText(String(html[cursor...]))
                break
            }
        }
        flushLine()

        let result = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "\n", attributes: base))
            }
            result.append(line)
        }
        for image in inlineImages where !usedCIDs.contains(MailPictures.name(image.contentID)) {
            if result.length > 0 {
                result.append(NSAttributedString(string: "\n", attributes: base))
            }
            result.append(inlineAttachment(for: image))
        }
        return result
    }

    private static func extractAttribute(_ name: String, from raw: String) -> String? {
        let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) else { return nil }
        for group in 1...3 {
            let range = match.range(at: group)
            if range.location != NSNotFound, let swiftRange = Range(range, in: raw) {
                return decodeEntities(String(raw[swiftRange]))
            }
        }
        return nil
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var cursor = text.startIndex
        while cursor < text.endIndex {
            guard text[cursor] == "&", let semi = text[cursor...].firstIndex(of: ";") else {
                result.append(text[cursor])
                cursor = text.index(after: cursor)
                continue
            }
            let entity = String(text[text.index(after: cursor)..<semi])
            if let decoded = decodeSingleEntity(entity) {
                result.append(decoded)
                cursor = text.index(after: semi)
            } else {
                result.append("&")
                cursor = text.index(after: cursor)
            }
        }
        return result
    }

    private static func decodeSingleEntity(_ entity: String) -> String? {
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos", "#39", "#x27": return "'"
        case "nbsp": return " "
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
               let value = UInt32(entity.dropFirst(2), radix: 16),
               let scalar = UnicodeScalar(value) {
                return String(scalar)
            }
            if entity.hasPrefix("#"),
               let value = UInt32(entity.dropFirst(1), radix: 10),
               let scalar = UnicodeScalar(value) {
                return String(scalar)
            }
            return nil
        }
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
