import Foundation

struct IMAPMailbox: Hashable, Sendable {
    var name: String
    var rawName: String
    var delimiter: String?
    var attributes: Set<String>

    var isSelectable: Bool {
        !attributes.contains("\\noselect") && !attributes.contains("\\nonexistent")
    }
}

struct IMAPStatus: Hashable, Sendable {
    var messages: Int
    var unseen: Int
    var uidNext: UInt32?
    var uidValidity: UInt32?
}

struct IMAPSelection: Hashable, Sendable {
    var exists: Int
    var uidValidity: UInt32?
    var uidNext: UInt32?
}

struct IMAPAddress: Hashable, Sendable {
    var name: String?
    var mailbox: String
    var host: String

    var address: String { host.isEmpty ? mailbox : "\(mailbox)@\(host)" }
}

struct IMAPEnvelope: Hashable, Sendable {
    var date: String?
    var subject: String?
    var from: [IMAPAddress]
    var sender: [IMAPAddress]
    var replyTo: [IMAPAddress]
    var to: [IMAPAddress]
    var cc: [IMAPAddress]
    var bcc: [IMAPAddress]
    var inReplyTo: String?
    var messageID: String?
}

struct IMAPBodyStructure: Hashable, Sendable {
    var type: String
    var subtype: String
    var parameters: [String: String]
    var contentID: String?
    var encoding: String?
    var size: Int?
    var disposition: String?
    var dispositionParameters: [String: String]
    var section: String
    var parts: [IMAPBodyStructure]

    var isMultipart: Bool { type == "multipart" }
    var charset: String? { parameters["charset"] }

    var filename: String? {
        dispositionParameters["filename"] ?? dispositionParameters["filename*"]
            ?? parameters["name"] ?? parameters["name*"]
    }

    var isAttachment: Bool {
        guard !isMultipart else { return false }
        if let disposition { return disposition == "attachment" }
        if type == "message" { return true }
        return filename != nil && type != "text"
    }

    var hasAttachments: Bool {
        isMultipart ? parts.contains(where: \.hasAttachments) : isAttachment
    }

    func firstPart(type: String, subtype: String) -> IMAPBodyStructure? {
        if isMultipart {
            for part in parts {
                if let found = part.firstPart(type: type, subtype: subtype) { return found }
            }
            return nil
        }
        guard !isAttachment, self.type == type.lowercased(), self.subtype == subtype.lowercased() else { return nil }
        return self
    }
}

struct IMAPFetch: Hashable, Sendable {
    var sequence: UInt32
    var uid: UInt32?
    var gmailThreadID: UInt64?
    var flags: Set<String> = []
    var internalDate: Date?
    var size: Int?
    var envelope: IMAPEnvelope?
    var bodyStructure: IMAPBodyStructure?
    var sections: [String: Data] = [:]

    mutating func merge(_ other: IMAPFetch) {
        uid = other.uid ?? uid
        gmailThreadID = other.gmailThreadID ?? gmailThreadID
        if !other.flags.isEmpty { flags = other.flags }
        internalDate = other.internalDate ?? internalDate
        size = other.size ?? size
        envelope = other.envelope ?? envelope
        bodyStructure = other.bodyStructure ?? bodyStructure
        sections.merge(other.sections) { _, new in new }
    }
}

enum IMAPModifiedUTF7 {
    static func encode(_ name: String) -> String {
        var out = ""
        var pending: [UInt16] = []
        func flush() {
            guard !pending.isEmpty else { return }
            let bytes = pending.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            let base64 = Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "/", with: ",")
                .replacingOccurrences(of: "=", with: "")
            out += "&\(base64)-"
            pending = []
        }
        for scalar in name.unicodeScalars {
            if (0x20...0x7E).contains(scalar.value) {
                flush()
                out += scalar == "&" ? "&-" : String(scalar)
            } else {
                pending += String(scalar).utf16
            }
        }
        flush()
        return out
    }

    static func decode(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        let scalars = Array(raw.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            guard scalars[index] == "&" else {
                out.append(scalars[index])
                index += 1
                continue
            }
            guard let end = scalars[(index + 1)...].firstIndex(of: "-") else { return raw }
            let encoded = String(String.UnicodeScalarView(scalars[(index + 1)..<end]))
            if encoded.isEmpty {
                out.append("&")
            } else {
                var base64 = encoded.replacingOccurrences(of: ",", with: "/")
                base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
                guard let data = Data(base64Encoded: base64), data.count % 2 == 0,
                      let text = String(data: data, encoding: .utf16BigEndian) else { return raw }
                out.append(contentsOf: text.unicodeScalars)
            }
            index = end + 1
        }
        return String(out)
    }
}

enum IMAPValue: Hashable, Sendable {
    case atom(String)
    case string(Data)
    case null
    case list([IMAPValue])

    var text: String? {
        switch self {
        case let .atom(atom): atom
        case let .string(data): IMAPValue.text(data)
        case .null, .list: nil
        }
    }

    var data: Data? {
        switch self {
        case let .string(data): data
        case let .atom(atom): Data(atom.utf8)
        case .null, .list: nil
        }
    }

    var number: UInt64? {
        if case let .atom(atom) = self { return UInt64(atom) }
        return nil
    }

    var number32: UInt32? { number.flatMap { UInt32(exactly: $0) } }

    var list: [IMAPValue]? {
        if case let .list(items) = self { return items }
        return nil
    }

    static func text(_ data: Data) -> String {
        MIMECharset.header(data)
    }
}

struct IMAPCondition: Hashable, Sendable {
    enum Kind: String, Sendable {
        case ok = "OK", no = "NO", bad = "BAD", preauth = "PREAUTH", bye = "BYE"
    }

    var kind: Kind
    var code: String?
    var codeArguments: [IMAPValue] = []
    var text: String
}

enum IMAPUntagged: Sendable {
    case condition(IMAPCondition)
    case capability([String])
    case list(IMAPMailbox)
    case status(rawName: String, IMAPStatus)
    case search([UInt32])
    case flags([String])
    case exists(Int)
    case expunge(UInt32)
    case fetch(IMAPFetch)
    case other(String)
}

enum IMAPResponse: Sendable {
    case continuation(String)
    case tagged(String, IMAPCondition)
    case untagged(IMAPUntagged)

    static func parse(_ bytes: [UInt8]) throws -> IMAPResponse {
        var parser = IMAPParser(bytes)
        if parser.consume(.plus) {
            parser.skipSpaces()
            return .continuation(parser.rest())
        }
        if parser.consume(.asterisk) {
            try parser.space()
            return .untagged(try untagged(&parser))
        }
        let tag = parser.atom()
        try parser.space()
        guard !tag.isEmpty, let kind = IMAPCondition.Kind(rawValue: parser.atom().uppercased()) else {
            throw parser.failure()
        }
        return .tagged(tag, parser.condition(kind))
    }

    private static func untagged(_ parser: inout IMAPParser) throws -> IMAPUntagged {
        if let first = parser.peek(), first.isDigit {
            let number = try parser.number()
            try parser.space()
            switch parser.atom().uppercased() {
            case "EXISTS": return .exists(Int(UInt32(clamping: number)))
            case "EXPUNGE": return .expunge(UInt32(clamping: number))
            case "FETCH":
                try parser.space()
                return .fetch(try fetch(&parser, sequence: UInt32(clamping: number)))
            case let name: return .other(name)
            }
        }
        let name = parser.atom().uppercased()
        if let kind = IMAPCondition.Kind(rawValue: name) {
            return .condition(parser.condition(kind))
        }
        switch name {
        case "CAPABILITY":
            return .capability(parser.rest().split(separator: " ").map(String.init))
        case "LIST":
            parser.skipSpaces()
            let attributes = try parser.value().list?.compactMap { $0.text?.lowercased() } ?? []
            parser.skipSpaces()
            let delimiter = try parser.value().text
            parser.skipSpaces()
            let rawName = try parser.astring()
            let name = rawName.uppercased() == "INBOX" ? "INBOX"
                : rawName.allSatisfy(\.isASCII) ? IMAPModifiedUTF7.decode(rawName) : rawName
            return .list(IMAPMailbox(name: name, rawName: rawName, delimiter: delimiter,
                                     attributes: Set(attributes)))
        case "STATUS":
            parser.skipSpaces()
            let rawName = try parser.astring()
            parser.skipSpaces()
            let items = try parser.value().list ?? []
            var counts: [String: UInt64] = [:]
            for pair in stride(from: 0, to: items.count - 1, by: 2) {
                if let item = items[pair].text?.uppercased(), let count = items[pair + 1].number {
                    counts[item] = count
                }
            }
            return .status(rawName: rawName, IMAPStatus(
                messages: Int(clamping: counts["MESSAGES"] ?? 0),
                unseen: Int(clamping: counts["UNSEEN"] ?? 0),
                uidNext: counts["UIDNEXT"].flatMap { UInt32(exactly: $0) },
                uidValidity: counts["UIDVALIDITY"].flatMap { UInt32(exactly: $0) }
            ))
        case "SEARCH":
            var numbers: [UInt32] = []
            while true {
                parser.skipSpaces()
                guard !parser.atEnd else { break }
                if let number = try parser.value().number32 { numbers.append(number) }
            }
            return .search(numbers)
        case "ESEARCH":
            var numbers: [UInt32] = []
            parser.skipSpaces()
            if parser.peek() == .openParen { _ = try parser.value() }
            while true {
                parser.skipSpaces()
                guard !parser.atEnd else { break }
                let item = parser.atom().uppercased()
                guard !item.isEmpty else { throw parser.failure() }
                guard item != "UID" else { continue }
                parser.skipSpaces()
                let value = try parser.value()
                if item == "ALL", let set = value.text { numbers += sequenceNumbers(set, atMost: mostNumbers - numbers.count) }
            }
            return .search(numbers)
        case "FLAGS":
            parser.skipSpaces()
            return .flags(try parser.value().list?.compactMap(\.text) ?? [])
        default:
            return .other(name)
        }
    }

    private static let mostNumbers = 1_000_000

    private static func sequenceNumbers(_ set: String, atMost most: Int) -> [UInt32] {
        var numbers: [UInt32] = []
        for run in set.split(separator: ",") {
            let ends = run.split(separator: ":").compactMap { UInt32($0) }
            guard let first = ends.first, let last = ends.last, ends.count <= 2 else { continue }
            let lowest = min(first, last), highest = max(first, last), room = UInt32(most - numbers.count)
            guard room > 0 else { break }
            numbers += (highest - lowest >= room ? highest - room + 1 : lowest)...highest
        }
        return numbers
    }

    private static func fetch(_ parser: inout IMAPParser, sequence: UInt32) throws -> IMAPFetch {
        var fetch = IMAPFetch(sequence: sequence)
        try parser.expect(.openParen)
        while true {
            parser.skipSpaces()
            if parser.consume(.closeParen) { break }
            let name = parser.atom(endingAt: IMAPParser.endsAttributeName).uppercased()
            guard !name.isEmpty else { throw parser.failure() }
            if parser.peek() == .openBracket {
                let section = try parser.section().uppercased()
                parser.skipOrigin()
                parser.skipSpaces()
                let value = try parser.value()
                if name.hasPrefix("BODY"), let data = value.data { fetch.sections[section] = data }
                continue
            }
            parser.skipSpaces()
            let value = try parser.value()
            switch name {
            case "UID": fetch.uid = value.number32
            case "X-GM-THRID": fetch.gmailThreadID = value.number
            case "FLAGS": fetch.flags = Set(value.list?.compactMap(\.text) ?? [])
            case "INTERNALDATE": fetch.internalDate = value.text.flatMap(IMAPDate.parse)
            case "RFC822.SIZE": fetch.size = value.number.map { Int(clamping: $0) }
            case "ENVELOPE": fetch.envelope = IMAPEnvelope(value)
            case "BODYSTRUCTURE", "BODY": fetch.bodyStructure = IMAPBodyStructure(value) ?? fetch.bodyStructure
            case "RFC822": fetch.sections[""] = value.data
            case "RFC822.HEADER": fetch.sections["HEADER"] = value.data
            case "RFC822.TEXT": fetch.sections["TEXT"] = value.data
            default: break
            }
        }
        return fetch
    }
}

extension IMAPEnvelope {
    init?(_ value: IMAPValue) {
        guard let fields = value.list, fields.count >= 10 else { return nil }
        func addresses(_ value: IMAPValue) -> [IMAPAddress] {
            (value.list ?? []).compactMap { entry in
                guard let parts = entry.list, parts.count >= 4,
                      let mailbox = parts[2].text, let host = parts[3].text else { return nil }
                return IMAPAddress(name: parts[0].text, mailbox: mailbox, host: host)
            }
        }
        self.init(
            date: fields[0].text, subject: fields[1].text,
            from: addresses(fields[2]), sender: addresses(fields[3]), replyTo: addresses(fields[4]),
            to: addresses(fields[5]), cc: addresses(fields[6]), bcc: addresses(fields[7]),
            inReplyTo: fields[8].text, messageID: fields[9].text
        )
    }
}

extension IMAPBodyStructure {
    init?(_ value: IMAPValue) {
        self.init(value, section: "1", multipartSection: "")
    }

    private init?(_ value: IMAPValue, section: String, multipartSection: String) {
        guard let fields = value.list, let first = fields.first else { return nil }
        if first.list != nil {
            var parts: [IMAPBodyStructure] = []
            var index = 0
            while index < fields.count, fields[index].list != nil {
                let number = multipartSection.isEmpty ? "\(index + 1)" : "\(multipartSection).\(index + 1)"
                if let part = IMAPBodyStructure(fields[index], section: number, multipartSection: number) {
                    parts.append(part)
                }
                index += 1
            }
            let disposition = Self.disposition(fields[safe: index + 2])
            self.init(type: "multipart", subtype: fields[safe: index]?.text?.lowercased() ?? "mixed",
                      parameters: Self.parameters(fields[safe: index + 1]), contentID: nil,
                      encoding: nil, size: nil, disposition: disposition.kind,
                      dispositionParameters: disposition.parameters, section: multipartSection, parts: parts)
            return
        }
        guard fields.count >= 7 else { return nil }
        let type = fields[0].text?.lowercased() ?? "application"
        let subtype = fields[1].text?.lowercased() ?? "octet-stream"
        var parts: [IMAPBodyStructure] = []
        var extensionStart = 7
        if type == "message", subtype == "rfc822" || subtype == "global", fields.count >= 10,
           fields[8].list != nil {
            parts = [IMAPBodyStructure(fields[8], section: "\(section).1", multipartSection: section)]
                .compactMap { $0 }
            extensionStart = 10
        } else if type == "text" {
            extensionStart = 8
        }
        let disposition = Self.disposition(fields[safe: extensionStart + 1])
        self.init(type: type, subtype: subtype, parameters: Self.parameters(fields[2]),
                  contentID: fields[3].text, encoding: fields[5].text?.lowercased(),
                  size: fields[6].number.map { Int(clamping: $0) }, disposition: disposition.kind,
                  dispositionParameters: disposition.parameters, section: section, parts: parts)
    }

    private static func parameters(_ value: IMAPValue?) -> [String: String] {
        guard let items = value?.list else { return [:] }
        var parameters: [String: String] = [:]
        for pair in stride(from: 0, to: items.count - 1, by: 2) {
            if let name = items[pair].text?.lowercased(), let value = items[pair + 1].text {
                parameters[name] = value
            }
        }
        return parameters
    }

    private static func disposition(_ value: IMAPValue?) -> (kind: String?, parameters: [String: String]) {
        if let items = value?.list, let kind = items.first?.text {
            return (kind.lowercased(), parameters(items[safe: 1]))
        }
        return (value?.text?.lowercased(), [:])
    }
}

enum IMAPDate {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    static func parse(_ text: String) -> Date? {
        let fields = text.split(separator: " ")
        guard fields.count == 3 else { return nil }
        let day = fields[0].split(separator: "-")
        let time = fields[1].split(separator: ":").compactMap { Int($0) }
        let zone = fields[2]
        guard day.count == 3, let dayNumber = Int(day[0]), let year = Int(day[2]),
              (1...31).contains(dayNumber), (1...9999).contains(year),
              let month = months.firstIndex(of: day[1].lowercased()), time.count == 3, time.allSatisfy({ (0...60).contains($0) }),
              zone.count == 5, let sign = zone.first, sign == "+" || sign == "-",
              let hours = Int(zone.dropFirst().prefix(2)), let minutes = Int(zone.suffix(2)) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let components = DateComponents(year: year, month: month + 1, day: dayNumber,
                                        hour: time[0], minute: time[1], second: time[2])
        guard let utc = calendar.date(from: components) else { return nil }
        let offset = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
        return utc.addingTimeInterval(TimeInterval(-offset))
    }

    static func format(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ number: Int?) -> String {
            let number = number ?? 0
            return number < 10 ? "0\(number)" : "\(number)"
        }
        let month = months[((parts.month ?? 1) - 1) % 12].capitalized
        return "\(two(parts.day))-\(month)-\(parts.year ?? 1970) \(two(parts.hour)):\(two(parts.minute)):\(two(parts.second)) +0000"
    }
}

struct IMAPParser {
    private static let deepest = 100

    private let bytes: [UInt8]
    private var index = 0
    private var depth = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    var atEnd: Bool { index >= bytes.count }

    func peek() -> UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    mutating func consume(_ byte: UInt8) -> Bool {
        guard peek() == byte else { return false }
        index += 1
        return true
    }

    mutating func expect(_ byte: UInt8) throws {
        guard consume(byte) else { throw failure() }
    }

    mutating func space() throws {
        try expect(.space)
        skipSpaces()
    }

    mutating func skipSpaces() {
        while peek() == .space { index += 1 }
    }

    mutating func rest() -> String {
        let text = IMAPValue.text(Data(bytes[min(index, bytes.count)...]))
        index = bytes.count
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func endsAtom(_ byte: UInt8) -> Bool {
        byte <= .space || byte == 0x7F || byte == .openParen || byte == .closeParen || byte == .quote
            || byte == .closeBracket
    }

    static func endsAttributeName(_ byte: UInt8) -> Bool {
        endsAtom(byte) || byte == .openBracket
    }

    static func endsAString(_ byte: UInt8) -> Bool {
        byte <= .space || byte == 0x7F || byte == .openParen || byte == .closeParen || byte == .quote
    }

    mutating func atom(endingAt ends: (UInt8) -> Bool = IMAPParser.endsAtom) -> String {
        let start = index
        while let byte = peek(), !ends(byte) { index += 1 }
        return IMAPValue.text(Data(bytes[start..<index]))
    }

    mutating func number() throws -> UInt64 {
        guard let number = UInt64(atom()) else { throw failure() }
        return number
    }

    mutating func astring() throws -> String {
        switch peek() {
        case .quote, .openBrace, .tilde:
            guard let text = try value().text else { throw failure() }
            return text
        default:
            let atom = atom(endingAt: IMAPParser.endsAString)
            guard !atom.isEmpty else { throw failure() }
            return atom
        }
    }

    mutating func value() throws -> IMAPValue {
        switch peek() {
        case .openParen:
            guard depth < Self.deepest else { return try emptiedList() }
            depth += 1
            defer { depth -= 1 }
            index += 1
            var items: [IMAPValue] = []
            while true {
                skipSpaces()
                if consume(.closeParen) { return .list(items) }
                guard !atEnd else { throw failure() }
                items.append(try value())
            }
        case .quote:
            return .string(try quoted())
        case .openBrace:
            return .string(try literal())
        case .tilde where index + 1 < bytes.count && bytes[index + 1] == .openBrace:
            index += 1
            return .string(try literal())
        case nil:
            throw failure()
        default:
            let atom = atom()
            guard !atom.isEmpty else { throw failure() }
            return atom.uppercased() == "NIL" ? .null : .atom(atom)
        }
    }

    private mutating func emptiedList() throws -> IMAPValue {
        var open = 0
        repeat {
            skipSpaces()
            if consume(.openParen) { open += 1 } else if consume(.closeParen) { open -= 1 } else { _ = try value() }
        } while open > 0
        return .list([])
    }

    mutating func condition(_ kind: IMAPCondition.Kind) -> IMAPCondition {
        skipSpaces()
        let textStart = index
        var code: String?
        var arguments: [IMAPValue] = []
        if consume(.openBracket) {
            code = atom().uppercased()
            while true {
                skipSpaces()
                guard let byte = peek(), byte != .closeBracket else { break }
                guard let argument = try? value() else {
                    while let byte = peek(), byte != .closeBracket { index += 1 }
                    break
                }
                arguments.append(argument)
            }
            _ = consume(.closeBracket)
        }
        index = textStart
        return IMAPCondition(kind: kind, code: code, codeArguments: arguments, text: rest())
    }

    mutating func section() throws -> String {
        try expect(.openBracket)
        let start = index
        var quoted = false
        while let byte = peek() {
            if byte == .quote { quoted.toggle() }
            if byte == .closeBracket, !quoted {
                let section = IMAPValue.text(Data(bytes[start..<index]))
                index += 1
                return section
            }
            index += 1
        }
        throw failure()
    }

    mutating func skipOrigin() {
        guard consume(.lessThan) else { return }
        while let byte = peek(), byte != .greaterThan { index += 1 }
        _ = consume(.greaterThan)
    }

    private mutating func quoted() throws -> Data {
        try expect(.quote)
        var out: [UInt8] = []
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == .backslash, index < bytes.count {
                out.append(bytes[index])
                index += 1
            } else if byte == .quote {
                return Data(out)
            } else {
                out.append(byte)
            }
        }
        throw failure()
    }

    private mutating func literal() throws -> Data {
        try expect(.openBrace)
        guard let length = Int(atom(endingAt: { !$0.isDigit })) else { throw failure() }
        _ = consume(.plus)
        try expect(.closeBrace)
        _ = consume(.carriageReturn)
        try expect(.lineFeed)
        guard length <= bytes.count - index else { throw failure() }
        let data = Data(bytes[index..<index + length])
        index += length
        return data
    }

    func failure() -> IMAPFailure {
        .unexpected(IMAPValue.text(Data(bytes.prefix(160))))
    }
}

extension UInt8 {
    fileprivate static let space: UInt8 = 0x20
    fileprivate static let quote: UInt8 = 0x22
    fileprivate static let openParen: UInt8 = 0x28
    fileprivate static let closeParen: UInt8 = 0x29
    fileprivate static let asterisk: UInt8 = 0x2A
    fileprivate static let plus: UInt8 = 0x2B
    fileprivate static let lessThan: UInt8 = 0x3C
    fileprivate static let greaterThan: UInt8 = 0x3E
    fileprivate static let openBracket: UInt8 = 0x5B
    fileprivate static let backslash: UInt8 = 0x5C
    fileprivate static let closeBracket: UInt8 = 0x5D
    fileprivate static let openBrace: UInt8 = 0x7B
    fileprivate static let closeBrace: UInt8 = 0x7D
    fileprivate static let tilde: UInt8 = 0x7E
    fileprivate static let carriageReturn: UInt8 = 0x0D
    fileprivate static let lineFeed: UInt8 = 0x0A

    fileprivate var isDigit: Bool { (0x30...0x39).contains(self) }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
