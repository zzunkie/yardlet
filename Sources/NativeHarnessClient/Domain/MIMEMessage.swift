import Foundation

enum MIMEWords {
    static func decode(_ header: String) -> String {
        guard header.contains("=?") else { return header }
        let source = header as NSString
        let matches = pattern.matches(in: header, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return header }
        var output = ""
        var last = 0
        var run: (letters: MIMECharset.Letters, bytes: [UInt8], start: Int, end: Int)?
        func flush() {
            guard let current = run else { return }
            output += MIMECharset.text(Data(current.bytes), in: current.letters)
                ?? source.substring(with: NSRange(location: current.start, length: current.end - current.start))
            run = nil
        }
        for match in matches {
            let gap = source.substring(with: NSRange(location: last, length: match.range.location - last))
            last = match.range.location + match.range.length
            let charset = source.substring(with: match.range(at: 1)).split(separator: "*").first.map(String.init) ?? ""
            guard let letters = MIMECharset.encoding(named: charset) else {
                flush()
                output += gap + source.substring(with: match.range)
                continue
            }
            let encoded = Array(source.substring(with: match.range(at: 3)).utf8)[...]
            let bytes = source.substring(with: match.range(at: 2)).uppercased() == "B"
                ? MIMETransfer.base64(encoded) : MIMETransfer.qEncoding(encoded)
            if let current = run, gap.allSatisfy(\.isWhitespace) {
                if current.letters == letters {
                    run = (letters, current.bytes + bytes, current.start, last)
                    continue
                }
                flush()
            } else {
                flush()
                output += gap
            }
            run = (letters, bytes, match.range.location, last)
        }
        flush()
        output += source.substring(from: last)
        return output
    }

    private static let pattern = try! NSRegularExpression(pattern: "=\\?([^?\\s]+)\\?([BbQq])\\?([^?\\s]*)\\?=")
}

enum MIMECharset {
    #if os(Windows)
    typealias Letters = WindowsLetters
    #else
    typealias Letters = String.Encoding
    #endif

    static func text(_ data: Data, in letters: Letters) -> String? {
        #if os(Windows)
        return letters.text(data)
        #else
        return String(data: data, encoding: letters)
        #endif
    }

    static func encoding(named name: String) -> Letters? {
        let key = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t")).lowercased()
        switch key {
        case "utf-8", "utf8", "us-ascii", "ascii", "unicode-1-1-utf-8": return .utf8
        case "iso-8859-1", "iso8859-1", "iso_8859-1", "latin1", "windows-1252", "cp1252": return .windowsCP1252
        default: break
        }
        #if canImport(Darwin)
        let cf: CFStringEncoding = if korean.contains(key) {
            CFStringEncoding(CFStringEncodings.dosKorean.rawValue)
        } else if chinese.contains(key) {
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        } else if japanese.contains(key) {
            CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
        } else {
            CFStringConvertIANACharSetNameToEncoding(key as CFString)
        }
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        #elseif os(Windows)
        if korean.contains(key) { return .korean }
        if chinese.contains(key) { return .chinese }
        return japanese.contains(key) ? .japanese : WindowsLetters(named: key)
        #else
        let iana = korean.contains(key) ? "cp949" : chinese.contains(key) ? "gb18030"
            : japanese.contains(key) ? "windows-31j" : key
        return String.Encoding(ianaName: iana)
        #endif
    }

    static func string(_ data: Data, charset: String?) -> String {
        let declared = charset.flatMap(encoding(named:)) ?? .utf8
        for cut in 0...min(3, data.count) {
            if let text = text(data.dropLast(cut), in: declared) { return text }
        }
        if declared != .utf8, let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    static func header(_ data: Data, charset: String? = nil) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        for encoding in [charset.flatMap(encoding(named:)), korean949] {
            if let encoding, let text = text(data, in: encoding) { return text }
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static let korean949 = encoding(named: "cp949")

    private static let korean: Set = [
        "ks_c_5601-1987", "ks_c_5601-1989", "ks_c_5601", "ksc5601", "ksc_5601", "euc-kr", "euckr", "x-euc-kr",
        "cp949", "ms949", "windows-949", "x-windows-949", "uhc", "korean", "csksc56011987", "iso-ir-149",
    ]
    private static let chinese: Set = ["gb2312", "gbk", "x-gbk", "cp936", "gb18030", "csgb2312", "euc-cn", "x-euc-cn"]
    private static let japanese: Set = ["shift_jis", "shift-jis", "sjis", "x-sjis", "ms_kanji", "windows-31j", "cp932", "csshiftjis"]
}

struct MIMEPart: Sendable {
    var headers: [(name: String, value: String)]
    var contentType: String
    var parameters: [String: String]
    var disposition: String?
    var filename: String?
    var children: [MIMEPart]
    var body: Data

    func header(_ name: String) -> String? {
        MIMEMessage.value(of: name, in: headers)
    }

    var text: String? {
        guard contentType.hasPrefix("text/") else { return nil }
        return MIMECharset.string(body, charset: parameters["charset"]).replacingOccurrences(of: "\r\n", with: "\n")
    }
}

enum MIMEMessage {
    static let depthLimit = 32

    static let messageTypes: Set<String> = ["message/rfc822", "message/global"]

    static func parse(_ raw: Data, opensEnclosed: Bool = true) -> MIMEPart {
        let bytes = [UInt8](raw)
        return entity(bytes[...], defaultType: "text/plain", depth: 0, opensEnclosed: opensEnclosed)
    }

    static func header(_ name: String, of raw: Data) -> String? {
        value(of: name, in: MIMEHeaders.split([UInt8](raw)[...]).headers)
    }

    fileprivate static func entity(_ bytes: ArraySlice<UInt8>, defaultType: String, depth: Int, opensEnclosed: Bool) -> MIMEPart {
        let (headers, content) = MIMEHeaders.split(bytes)
        return entity(headers: headers, content: content, defaultType: defaultType, depth: depth, opensEnclosed: opensEnclosed)
    }

    fileprivate static func entity(headers: [(name: String, value: String)], content: ArraySlice<UInt8>,
                       defaultType: String, depth: Int, opensEnclosed: Bool = true) -> MIMEPart {
        let type = MIMEHeaderValue(value(of: "Content-Type", in: headers) ?? "")
        let contentType = type.isMediaType ? type.value : defaultType
        let disposition = value(of: "Content-Disposition", in: headers).map(MIMEHeaderValue.init)
        let filename = (disposition?.parameters["filename"] ?? type.parameters["name"])
            .map { MIMEWords.decode($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let decoded = MIMETransfer.decode(content, encoding: value(of: "Content-Transfer-Encoding", in: headers))
        var children: [MIMEPart] = []
        var body = Data()
        if depth < depthLimit, contentType.hasPrefix("multipart/"),
           case let parts = MIMEMultipart.parts(of: decoded, boundary: type.parameters["boundary"]), !parts.isEmpty {
            let childType = contentType == "multipart/digest" ? "message/rfc822" : "text/plain"
            children = parts.map { entity($0, defaultType: childType, depth: depth + 1, opensEnclosed: opensEnclosed) }
        } else if depth < depthLimit, opensEnclosed || depth == 0, messageTypes.contains(contentType) {
            children = [entity(decoded, defaultType: "text/plain", depth: depth + 1, opensEnclosed: opensEnclosed)]
            body = Data(decoded)
        } else {
            body = Data(decoded)
        }
        return MIMEPart(
            headers: headers,
            contentType: contentType,
            parameters: type.parameters,
            disposition: disposition.map(\.value).flatMap { $0.isEmpty ? nil : $0 },
            filename: filename.flatMap { $0.isEmpty ? nil : $0 },
            children: children,
            body: body
        )
    }

    fileprivate static func value(of name: String, in headers: [(name: String, value: String)]) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

extension MIMEPart {
    var plainText: String? { bodies.plain.map { part(at: $0) }?.text }

    var html: String? { bodies.html.map { part(at: $0) }?.text }

    var attachments: [MIMEPart] {
        let chosen = bodies
        var found: [MIMEPart] = []
        func walk(_ part: MIMEPart, _ path: [Int]) {
            if path.isEmpty, part.isMessage { return walk(part.children[0], [0]) }
            if part.contentType.hasPrefix("multipart/"), !part.children.isEmpty {
                for (index, child) in part.children.enumerated() { walk(child, path + [index]) }
                return
            }
            guard path != chosen.plain, path != chosen.html else { return }
            if MIMEMessage.messageTypes.contains(part.contentType) || part.filename != nil || part.disposition == "attachment" { found.append(part) }
        }
        walk(self, [])
        return found
    }

    var bodyText: String {
        GmailText.bodyText(plain: plainText, html: html) ?? ""
    }

    private var isMessage: Bool {
        MIMEMessage.messageTypes.contains(contentType) && children.count == 1
    }

    var shownName: String {
        if let filename { return filename }
        guard MIMEMessage.messageTypes.contains(contentType) else { return L10n.string("Attachment") }
        let subject = (children.first?.header("Subject") ?? MIMEMessage.header("Subject", of: body)).map(MIMEWords.decode) ?? ""
        let words = subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (words.isEmpty ? L10n.string("Mail") : String(words.prefix(120))) + ".eml"
    }

    private func part(at path: [Int]) -> MIMEPart {
        path.reduce(self) { $0.children[$1] }
    }

    private var bodies: (plain: [Int]?, html: [Int]?) {
        func find(_ part: MIMEPart, _ path: [Int]) -> (plain: [Int]?, html: [Int]?) {
            if part.isMessage { return find(part.children[0], path + [0]) }
            if part.contentType.hasPrefix("multipart/") {
                let indexed = Array(part.children.enumerated())
                if part.contentType == "multipart/alternative" {
                    var found: (plain: [Int]?, html: [Int]?) = (nil, nil)
                    for (index, child) in indexed {
                        let inner = find(child, path + [index])
                        found = (found.plain ?? inner.plain, found.html ?? inner.html)
                    }
                    return found
                }
                for (index, child) in indexed.filter({ !$0.element.isMessage }) + indexed.filter({ $0.element.isMessage }) {
                    let inner = find(child, path + [index])
                    if inner.plain != nil || inner.html != nil { return inner }
                }
                return (nil, nil)
            }
            guard part.disposition != "attachment" else { return (nil, nil) }
            switch part.contentType {
            case "text/plain": return (path, nil)
            case "text/html": return (nil, path)
            default: return (nil, nil)
            }
        }
        return find(self, [])
    }
}

enum MIMESnippet {
    static let limit = 200

    static func text(fromPartial data: Data, transferEncoding: String?, charset: String?, contentType: String?,
                     boundary: String?) -> String {
        var type = contentType ?? (boundary == nil ? "text/plain" : "multipart/mixed")
        if let charset { type += "; charset=\"\(charset)\"" }
        if let boundary { type += "; boundary=\"\(boundary)\"" }
        var headers = [(name: "Content-Type", value: type)]
        if let transferEncoding { headers.append((name: "Content-Transfer-Encoding", value: transferEncoding)) }
        let bytes = [UInt8](data)
        let part = MIMEMessage.entity(headers: headers, content: bytes[...], defaultType: "text/plain", depth: 0)
        let plain = part.plainText
        if let plain, !GmailText.isHTML(plain), case let text = collapsed(plain), !text.isEmpty { return text }
        return (part.html ?? plain).map { collapsed(GmailText.plainText(fromHTML: withoutCutMarkup($0))) } ?? ""
    }

    private static func collapsed(_ text: String) -> String {
        let visible = String(text.unicodeScalars.filter {
            $0.properties.generalCategory != .format && $0 != "\u{034F}"
        })
        return String(visible.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(limit))
    }

    private static func withoutCutMarkup(_ html: String) -> String {
        var text = html
        func remove(_ pattern: String) {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        remove("<(script|style|head)\\b[^>]*>[\\s\\S]*?</\\1\\s*>")
        remove("<(script|style|head)\\b[\\s\\S]*$")
        remove("<!--(?:(?!-->)[\\s\\S])*$")
        remove("<[^>]*$")
        remove("&(zwnj|zwj|shy|lrm|rlm);")
        return text
    }
}

struct MIMEHeaderValue {
    var value: String
    var parameters: [String: String]

    init(_ header: String) {
        var segments = Self.segments(header)
        let head = segments.removeFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        let token = head.prefix { !$0.isWhitespace && $0 != "(" }
        let rest = head.dropFirst(token.count)
        if rest.contains("=") { segments.insert(String(rest), at: 0) }
        value = token.lowercased()

        var plain: [String: String] = [:]
        var sections: [String: [(index: Int, encoded: Bool, value: String)]] = [:]
        for segment in segments {
            guard let equals = segment.firstIndex(of: "=") else { continue }
            let key = segment[..<equals].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = Self.unquoted(segment[segment.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines))
            guard !key.isEmpty else { continue }
            if let star = key.firstIndex(of: "*") {
                let name = String(key[..<star])
                var suffix = key[key.index(after: star)...]
                let encoded = suffix.isEmpty || suffix.hasSuffix("*")
                if suffix.hasSuffix("*") { suffix = suffix.dropLast() }
                if !name.isEmpty, let index = suffix.isEmpty ? 0 : Int(suffix) {
                    sections[name, default: []].append((index, encoded, value))
                    continue
                }
            }
            if plain[key] == nil { plain[key] = value }
        }
        for (name, parts) in sections {
            var charset: String?
            var bytes: [UInt8] = []
            for part in parts.sorted(by: { $0.index < $1.index }) {
                guard part.encoded else {
                    bytes += Array(part.value.utf8)
                    continue
                }
                var text = Substring(part.value)
                if part.index == 0 {
                    let quotes = text.indices.filter { text[$0] == "'" }
                    if quotes.count >= 2 {
                        charset = String(text[..<quotes[0]])
                        text = text[text.index(after: quotes[1])...]
                    }
                }
                bytes += MIMETransfer.percentDecoded(Array(text.utf8)[...])
            }
            plain[name] = MIMECharset.string(Data(bytes), charset: charset.flatMap { $0.isEmpty ? nil : $0 })
        }
        parameters = plain
    }

    var isMediaType: Bool {
        let halves = value.split(separator: "/", omittingEmptySubsequences: false)
        return halves.count == 2 && !halves[0].isEmpty && !halves[1].isEmpty
    }

    private static func segments(_ header: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var quoted = false
        var escaped = false
        for character in header {
            if escaped {
                escaped = false
            } else if quoted, character == "\\" {
                escaped = true
            } else if character == "\"" {
                quoted.toggle()
            } else if character == ";", !quoted {
                segments.append(current)
                current = ""
                continue
            }
            current.append(character)
        }
        segments.append(current)
        return segments
    }

    private static func unquoted(_ value: String) -> String {
        guard value.hasPrefix("\"") else { return value }
        var result = ""
        var escaped = false
        for character in value.dropFirst() {
            if escaped {
                if character != "\"", character != "\\" { result.append("\\") }
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                break
            } else {
                result.append(character)
            }
        }
        if escaped { result.append("\\") }
        return result
    }
}

private enum MIMEHeaders {
    static func split(_ bytes: ArraySlice<UInt8>) -> (headers: [(name: String, value: String)], content: ArraySlice<UInt8>) {
        var fields: [(name: String, value: [UInt8])] = []
        var index = bytes.startIndex
        let end = bytes.endIndex
        var contentStart = end
        while index < end {
            let lineBreak = bytes[index...].firstIndex(of: 0x0A) ?? end
            var lineEnd = lineBreak
            if lineEnd > index, bytes[lineEnd - 1] == 0x0D { lineEnd -= 1 }
            let next = lineBreak < end ? lineBreak + 1 : end
            let line = bytes[index..<lineEnd]
            if line.isEmpty {
                contentStart = next
                break
            }
            if line.first == 0x20 || line.first == 0x09, !fields.isEmpty {
                fields[fields.count - 1].value += line
            } else if let colon = line.firstIndex(of: 0x3A), let name = fieldName(line[..<colon]) {
                fields.append((name, Array(line[(colon + 1)...])))
            } else if !(index == bytes.startIndex && line.starts(with: "From ".utf8)) {
                contentStart = index
                break
            }
            index = next
        }
        var charset: String?
        if let type = fields.first(where: { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }) {
            charset = MIMEHeaderValue(String(decoding: type.value, as: UTF8.self)).parameters["charset"]
        }
        let headers = fields.map { field in
            let text = MIMECharset.header(Data(field.value), charset: charset)
            return (name: field.name, value: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (headers, bytes[contentStart..<end])
    }

    private static func fieldName(_ bytes: ArraySlice<UInt8>) -> String? {
        var name = bytes
        while let last = name.last, last == 0x20 || last == 0x09 { name = name.dropLast() }
        guard !name.isEmpty, name.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return String(decoding: name, as: UTF8.self)
    }
}

private enum MIMEMultipart {
    static func parts(of content: ArraySlice<UInt8>, boundary: String?) -> [ArraySlice<UInt8>] {
        if let boundary, !boundary.isEmpty {
            let found = parts(of: content, delimiter: Array(boundary.utf8))
            if !found.isEmpty { return found }
        }
        guard let guessed = firstDelimiter(in: content) else { return [] }
        return parts(of: content, delimiter: guessed)
    }

    private static func parts(of content: ArraySlice<UInt8>, delimiter boundary: [UInt8]) -> [ArraySlice<UInt8>] {
        var parts: [ArraySlice<UInt8>] = []
        var partStart: Int?
        var index = content.startIndex
        let end = content.endIndex
        while index < end {
            let lineBreak = content[index...].firstIndex(of: 0x0A) ?? end
            var lineEnd = lineBreak
            if lineEnd > index, content[lineEnd - 1] == 0x0D { lineEnd -= 1 }
            let next = lineBreak < end ? lineBreak + 1 : end
            if lineEnd - index >= boundary.count + 2, content[index] == 0x2D, content[index + 1] == 0x2D,
               content[(index + 2)..<(index + 2 + boundary.count)].elementsEqual(boundary) {
                var rest = index + 2 + boundary.count
                let closing = rest + 2 <= lineEnd && content[rest] == 0x2D && content[rest + 1] == 0x2D
                if closing { rest += 2 }
                if content[rest..<lineEnd].allSatisfy({ $0 == 0x20 || $0 == 0x09 }) {
                    if let start = partStart {
                        var partEnd = index
                        if partEnd > start, content[partEnd - 1] == 0x0A { partEnd -= 1 }
                        if partEnd > start, content[partEnd - 1] == 0x0D { partEnd -= 1 }
                        parts.append(content[start..<partEnd])
                    }
                    if closing { return parts }
                    partStart = next
                }
            }
            index = next
        }
        if let start = partStart, start < end { parts.append(content[start..<end]) }
        return parts
    }

    private static func firstDelimiter(in content: ArraySlice<UInt8>) -> [UInt8]? {
        var index = content.startIndex
        while index < content.endIndex {
            let lineBreak = content[index...].firstIndex(of: 0x0A) ?? content.endIndex
            var line = content[index..<lineBreak]
            while let last = line.last, last == 0x0D || last == 0x20 || last == 0x09 { line = line.dropLast() }
            if line.count > 2, line.starts(with: [0x2D, 0x2D]) { return Array(line.dropFirst(2)) }
            index = lineBreak + 1
        }
        return nil
    }
}

enum MIMETransfer {
    static func decode(_ content: ArraySlice<UInt8>, encoding: String?, prefixLimit: Int = .max) -> ArraySlice<UInt8> {
        let token = encoding?.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t"))
            .prefix { !$0.isWhitespace && $0 != ";" && $0 != "(" }.lowercased()
        switch token {
        case "base64"?: return base64(content, prefixLimit: prefixLimit)[...]
        case "quoted-printable"?: return quotedPrintable(content, prefixLimit: prefixLimit)[...]
        default: return content.prefix(prefixLimit)
        }
    }

    static func base64(_ input: ArraySlice<UInt8>, prefixLimit: Int = .max) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(min(input.count / 4 * 3 + 3, prefixLimit))
        var accumulator: UInt32 = 0
        var bits = 0
        base64Values.withUnsafeBufferPointer { values in
            for byte in input {
                let value = values[Int(byte)]
                if value < 64 {
                    accumulator = accumulator << 6 | UInt32(value)
                    bits += 6
                    if bits >= 8 {
                        guard output.count < prefixLimit else { return }
                        bits -= 8
                        output.append(UInt8(truncatingIfNeeded: accumulator >> UInt32(bits)))
                    }
                } else if value == base64Padding {
                    accumulator = 0
                    bits = 0
                }
            }
        }
        return output
    }

    private static func quotedPrintable(_ input: ArraySlice<UInt8>, prefixLimit: Int) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(min(input.count, prefixLimit))
        var index = input.startIndex
        let end = input.endIndex
        while index < end && output.count < prefixLimit {
            let byte = input[index]
            if byte == 0x3D {
                if index + 2 < end, let high = hexValue(input[index + 1]), let low = hexValue(input[index + 2]) {
                    output.append(high << 4 | low)
                    index += 3
                    continue
                }
                var after = index + 1
                while after < end, input[after] == 0x20 || input[after] == 0x09 { after += 1 }
                if after == end || (index + 2 == end && hexValue(input[index + 1]) != nil) {
                    index = end
                } else if input[after] == 0x0A {
                    index = after + 1
                } else if input[after] == 0x0D {
                    index = after + 1
                    if index < end, input[index] == 0x0A { index += 1 }
                } else {
                    output.append(byte)
                    index += 1
                }
            } else if byte == 0x20 || byte == 0x09 {
                var after = index
                while after < end, input[after] == 0x20 || input[after] == 0x09 { after += 1 }
                if after == end || input[after] == 0x0A || input[after] == 0x0D {
                    index = after
                } else {
                    output += input[index..<after].prefix(prefixLimit - output.count)
                    index = after
                }
            } else {
                output.append(byte)
                index += 1
            }
        }
        return output
    }

    static func qEncoding(_ input: ArraySlice<UInt8>) -> [UInt8] {
        escaped(input, marker: 0x3D, underscoreIsSpace: true)
    }

    static func percentDecoded(_ input: ArraySlice<UInt8>) -> [UInt8] {
        escaped(input, marker: 0x25, underscoreIsSpace: false)
    }

    private static func escaped(_ input: ArraySlice<UInt8>, marker: UInt8, underscoreIsSpace: Bool) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var index = input.startIndex
        while index < input.endIndex {
            let byte = input[index]
            if byte == marker, index + 2 < input.endIndex,
               let high = hexValue(input[index + 1]), let low = hexValue(input[index + 2]) {
                output.append(high << 4 | low)
                index += 3
                continue
            }
            output.append(underscoreIsSpace && byte == 0x5F ? 0x20 : byte)
            index += 1
        }
        return output
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x37
        case 0x61...0x66: byte - 0x57
        default: nil
        }
    }

    private static let base64Padding: UInt8 = 65
    private static let base64Values: [UInt8] = {
        var values = [UInt8](repeating: 64, count: 256)
        for (value, byte) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() {
            values[Int(byte)] = UInt8(value)
        }
        values[Int(UInt8(ascii: "="))] = base64Padding
        return values
    }()
}
