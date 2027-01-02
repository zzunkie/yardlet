import Foundation

struct MailInlineImage: Codable, Equatable, Hashable, Sendable {
    var contentID: String
    var filename: String
    var mimeType: String
    var fileURL: URL

    init(contentID: String, filename: String, mimeType: String, fileURL: URL) {
        self.contentID = MailRichText.sanitizedContentID(contentID)
        self.filename = MailRichText.sanitizedFilename(filename)
        self.mimeType = MailRichText.sanitizedMIMEType(mimeType)
        self.fileURL = fileURL
    }
}

enum MailRichText {
    private static let allowedSchemes: Set<String> = ["http", "https", "mailto"]
    private static let allowedTags: Set<String> = [
        "p", "div", "br", "b", "strong", "i", "em", "u", "a", "ul", "ol", "li", "blockquote", "img", "span", "hr",
    ]
    private static let droppedContainerTags: Set<String> = [
        "script", "style", "iframe", "object", "embed", "applet", "form", "noscript", "svg", "math", "template",
    ]
    private static let voidTags: Set<String> = ["br", "img", "hr"]

    static func sanitizedContentID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_@+"))
        let cleaned = String(raw.unicodeScalars.filter { allowed.contains($0) })
        guard !cleaned.isEmpty else { return "inline-\(UUID().uuidString.lowercased())@yardlet.invalid" }
        return cleaned.contains("@") ? cleaned : "\(cleaned)@yardlet.invalid"
    }

    static func sanitizedFilename(_ raw: String) -> String {
        let base = (raw as NSString).lastPathComponent
        let cleaned = String(base.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
                && $0 != "/" && $0 != "\\" && $0 != "\"" && $0 != ";"
        }).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "attachment" : cleaned
    }

    static func sanitizedMIMEType(_ raw: String) -> String {
        let token = raw.split(separator: ";", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        let parts = token.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".+-"))
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              parts.allSatisfy({ part in part.unicodeScalars.allSatisfy { allowed.contains($0) } }) else {
            return "application/octet-stream"
        }
        return token
    }

    static func headerSafe(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.map { scalar -> UnicodeScalar in
            CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) ? " " : scalar
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
    }

    static func sanitizedLinkURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) })
        else { return nil }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              allowedSchemes.contains(scheme),
              let url = components.url else { return nil }
        if scheme == "mailto" {
            let target = components.path.trimmingCharacters(in: .whitespaces)
            return target.contains("@") && !target.contains(" ") ? url : nil
        }
        guard let host = components.host, !host.isEmpty else { return nil }
        return url
    }

    static func normalizeLinkInput(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = sanitizedLinkURL(trimmed) { return direct }
        guard !trimmed.isEmpty, !trimmed.contains(":"), !trimmed.contains(" "), trimmed.contains(".") else { return nil }
        return sanitizedLinkURL("https://" + trimmed)
    }

    static func escapedHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func escapedAttribute(_ text: String) -> String {
        escapedHTML(text)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func sanitizeHTML(_ html: String) -> String {
        var result = ""
        result.reserveCapacity(html.count)
        let scalars = Array(html.unicodeScalars)
        let count = scalars.count
        var index = 0
        var droppedStack: [String] = []

        while index < count {
            if scalars[index] == "<" {
                if startsWith(scalars, at: index, "<!--") {
                    index = advancePast(scalars, from: index + 4, marker: "-->")
                    continue
                }
                guard let close = findTagClose(in: scalars, from: index + 1) else {
                    if droppedStack.isEmpty { result += "&lt;" }
                    index += 1
                    continue
                }
                let rawTag = String(String.UnicodeScalarView(scalars[(index + 1)..<close]))
                index = close + 1
                guard let parsed = parseTag(rawTag) else { continue }
                if !droppedStack.isEmpty {
                    if parsed.isClosing, let match = droppedStack.lastIndex(of: parsed.name) {
                        droppedStack.removeSubrange(match..<droppedStack.count)
                    } else if !parsed.isClosing, !parsed.isSelfClosing, droppedContainerTags.contains(parsed.name) {
                        droppedStack.append(parsed.name)
                    }
                    continue
                }
                if droppedContainerTags.contains(parsed.name) {
                    if !parsed.isClosing, !parsed.isSelfClosing { droppedStack.append(parsed.name) }
                    continue
                }
                guard allowedTags.contains(parsed.name) else { continue }
                if parsed.isClosing {
                    if !voidTags.contains(parsed.name) { result += "</\(parsed.name)>" }
                    continue
                }
                result += renderSafeTag(parsed)
            } else {
                let start = index
                while index < count, scalars[index] != "<" { index += 1 }
                if droppedStack.isEmpty {
                    result += String(String.UnicodeScalarView(scalars[start..<index]))
                }
            }
        }
        return result
    }

    static func normalizePastedHTML(_ html: String) -> String {
        sanitizeHTML(html)
    }

    static func html(fromPlainText text: String, inlineImages: [MailInlineImage] = []) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [String] = []
        var quoteLines: [String] = []
        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            let inner = quoteLines.map { escapedHTML($0) }.joined(separator: "<br>")
            blocks.append("<blockquote>\(inner)</blockquote>")
            quoteLines.removeAll()
        }
        for line in lines {
            if line.hasPrefix("> ") {
                quoteLines.append(String(line.dropFirst(2)))
            } else if line == ">" {
                quoteLines.append("")
            } else {
                flushQuote()
                if line.isEmpty {
                    blocks.append("<p><br></p>")
                } else {
                    blocks.append("<p>\(escapedHTML(line))</p>")
                }
            }
        }
        flushQuote()
        var body = blocks.joined()
        for image in inlineImages {
            let marker = "cid:\(image.contentID)"
            if !body.contains(marker) {
                body += "<p><img src=\"\(escapedAttribute(marker))\" alt=\"\(escapedAttribute(image.filename))\"></p>"
            }
        }
        return body
    }

    static func plainText(fromHTML html: String) -> String {
        let cleaned = sanitizeHTML(html)
        var output = ""
        let scalars = Array(cleaned.unicodeScalars)
        let count = scalars.count
        var index = 0
        var listCounters: [Int?] = []

        while index < count {
            if scalars[index] == "<", let close = findTagClose(in: scalars, from: index + 1) {
                let rawTag = String(String.UnicodeScalarView(scalars[(index + 1)..<close]))
                index = close + 1
                guard let parsed = parseTag(rawTag) else { continue }
                switch (parsed.name, parsed.isClosing) {
                case ("br", false):
                    output += "\n"
                case ("ul", false):
                    listCounters.append(nil)
                case ("ol", false):
                    listCounters.append(0)
                case ("ul", true), ("ol", true):
                    if !listCounters.isEmpty { listCounters.removeLast() }
                    if !output.hasSuffix("\n") { output += "\n" }
                case ("li", false):
                    if !output.isEmpty, !output.hasSuffix("\n") { output += "\n" }
                    if let last = listCounters.last, let number = last {
                        let next = number + 1
                        listCounters[listCounters.count - 1] = next
                        output += "\(next). "
                    } else {
                        output += "• "
                    }
                case ("li", true), ("p", true), ("div", true), ("blockquote", true):
                    if !output.hasSuffix("\n") { output += "\n" }
                case ("hr", false):
                    if !output.isEmpty, !output.hasSuffix("\n") { output += "\n" }
                    output += "---\n"
                default:
                    break
                }
            } else {
                let start = index
                while index < count, scalars[index] != "<" { index += 1 }
                output += decodeEntities(String(String.UnicodeScalarView(scalars[start..<index])))
            }
        }
        return output.trimmingCharacters(in: CharacterSet.newlines)
    }

    private struct ParsedTag {
        var name: String
        var isClosing: Bool
        var isSelfClosing: Bool
        var attributes: [String: String]
    }

    private static func renderSafeTag(_ tag: ParsedTag) -> String {
        switch tag.name {
        case "a":
            guard let rawHref = tag.attributes["href"], let url = sanitizedLinkURL(decodeEntities(rawHref)) else {
                return "<a>"
            }
            return "<a href=\"\(escapedAttribute(url.absoluteString))\">"
        case "img":
            guard let rawSrc = tag.attributes["src"] else { return "" }
            let decoded = decodeEntities(rawSrc).trimmingCharacters(in: .whitespacesAndNewlines)
            guard decoded.lowercased().hasPrefix("cid:") else { return "" }
            let cid = sanitizedContentID(String(decoded.dropFirst(4)))
            let alt = tag.attributes["alt"].map { decodeEntities($0) } ?? ""
            return "<img src=\"cid:\(escapedAttribute(cid))\" alt=\"\(escapedAttribute(alt))\">"
        case "br":
            return "<br>"
        case "hr":
            return "<hr>"
        default:
            return "<\(tag.name)>"
        }
    }

    private static func parseTag(_ raw: String) -> ParsedTag? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("!"), !trimmed.hasPrefix("?") else { return nil }
        let isClosing = trimmed.hasPrefix("/")
        let isSelfClosing = !isClosing && trimmed.hasSuffix("/")
        var body = trimmed
        if isClosing { body = String(body.dropFirst()) }
        if isSelfClosing { body = String(body.dropLast()) }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String(body.prefix { $0.isLetter || $0.isNumber }).lowercased()
        guard !name.isEmpty else { return nil }
        let rest = String(body.dropFirst(name.count))
        return ParsedTag(name: name, isClosing: isClosing, isSelfClosing: isSelfClosing,
                         attributes: isClosing ? [:] : parseAttributes(rest))
    }

    private static func parseAttributes(_ text: String) -> [String: String] {
        var attributes: [String: String] = [:]
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var index = 0
        while index < count {
            while index < count, CharacterSet.whitespacesAndNewlines.contains(scalars[index]) { index += 1 }
            let keyStart = index
            while index < count, scalars[index] != "=", !CharacterSet.whitespacesAndNewlines.contains(scalars[index]) {
                index += 1
            }
            let key = String(String.UnicodeScalarView(scalars[keyStart..<index])).lowercased()
            while index < count, CharacterSet.whitespacesAndNewlines.contains(scalars[index]) { index += 1 }
            guard !key.isEmpty, index < count, scalars[index] == "=" else { continue }
            index += 1
            while index < count, CharacterSet.whitespacesAndNewlines.contains(scalars[index]) { index += 1 }
            guard index < count else { break }
            let value: String
            if scalars[index] == "\"" || scalars[index] == "'" {
                let quote = scalars[index]
                index += 1
                let valStart = index
                while index < count, scalars[index] != quote { index += 1 }
                value = String(String.UnicodeScalarView(scalars[valStart..<index]))
                if index < count { index += 1 }
            } else {
                let valStart = index
                while index < count, !CharacterSet.whitespacesAndNewlines.contains(scalars[index]) { index += 1 }
                value = String(String.UnicodeScalarView(scalars[valStart..<index]))
            }
            if attributes[key] == nil { attributes[key] = value }
        }
        return attributes
    }

    private static func findTagClose(in scalars: [UnicodeScalar], from start: Int) -> Int? {
        var index = start
        var quote: UnicodeScalar?
        while index < scalars.count {
            let scalar = scalars[index]
            if let active = quote {
                if scalar == active { quote = nil }
            } else if scalar == "\"" || scalar == "'" {
                quote = scalar
            } else if scalar == ">" {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func startsWith(_ scalars: [UnicodeScalar], at index: Int, _ prefix: String) -> Bool {
        let target = Array(prefix.unicodeScalars)
        guard index + target.count <= scalars.count else { return false }
        for offset in 0..<target.count where scalars[index + offset] != target[offset] { return false }
        return true
    }

    private static func advancePast(_ scalars: [UnicodeScalar], from start: Int, marker: String) -> Int {
        var index = start
        while index < scalars.count {
            if startsWith(scalars, at: index, marker) { return index + marker.unicodeScalars.count }
            index += 1
        }
        return scalars.count
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
