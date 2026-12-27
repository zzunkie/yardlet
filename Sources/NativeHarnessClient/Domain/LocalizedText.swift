import Foundation

struct LocalizedText: Codable, Equatable, Sendable {
    let key: String
    var args: [LocalizedText] = []
    var isVerbatim = false

    init(_ key: String, _ args: LocalizedText...) {
        self.key = key
        self.args = args
    }

    static func verbatim(_ text: String) -> LocalizedText {
        var text = LocalizedText(text)
        text.isVerbatim = true
        return text
    }

    var resolved: String {
        resolved { L10n.string($0) } ?? key
    }

    func resolved(_ lookup: (String) -> String?) -> String? {
        if isVerbatim { return key }
        guard let format = lookup(key) else { return nil }
        let values = args.compactMap { $0.resolved(lookup) as NSString? }
        guard values.count == args.count, Self.placeholderCount(format) == values.count else { return nil }
        if values.isEmpty { return format.replacingOccurrences(of: "%%", with: "%") }
        return String(format: KoreanParticles.fitted(format, values), arguments: values)
    }

    static func placeholderCount(_ format: String) -> Int {
        var count = 0
        var index = format.startIndex
        while let percent = format[index...].firstIndex(of: "%") {
            let next = format.index(after: percent)
            guard next < format.endIndex else { return -1 }
            if format[next] == "%" {
                index = format.index(after: next)
                continue
            }
            var cursor = next
            while cursor < format.endIndex, format[cursor].isNumber { cursor = format.index(after: cursor) }
            if cursor < format.endIndex, format[cursor] == "$" { cursor = format.index(after: cursor) }
            guard cursor < format.endIndex, format[cursor] == "@" else { return -1 }
            count += 1
            index = format.index(after: cursor)
        }
        return count
    }
}

extension L10n {
    static func lookup(_ key: String) -> String? {
        let missing = "\u{1}"
        let value = string(key, fallback: missing)
        return value == missing ? nil : value
    }
}
