import Foundation

struct RemoteHiddenText: Sendable {
    static let mark = "•••"

    let shown: String
    private let original: String
    private let hidden: [String: String]?

    init(_ original: String, masked: String) {
        self.original = original
        guard masked != original, masked.contains(Self.mark) else {
            shown = masked
            hidden = [:]
            return
        }
        var literals = masked.components(separatedBy: Self.mark)
        let last = literals.removeLast()
        literals = [literals.first ?? ""] + literals.dropFirst().filter { !$0.isEmpty } + [last]
        guard let parts = Self.parts(of: original, between: literals) else {
            shown = masked
            hidden = nil
            return
        }
        let isNumbered = Set(parts).count > 1
        var numbers: [String: String] = [:]
        for part in parts where numbers[part] == nil { numbers[part] = isNumbered ? String(numbers.count + 1) : "" }
        hidden = Dictionary(uniqueKeysWithValues: numbers.map { ($0.value, $0.key) })
        shown = zip(literals, parts).map { $0 + Self.mark + (numbers[$1] ?? "") }.joined() + last
    }

    static func couldShow(_ original: String, as shown: String) -> Bool {
        var literals = shown.components(separatedBy: mark)
        guard literals.count > 1 else { return original == shown }
        for index in literals.indices.dropFirst() {
            literals[index] = String(literals[index].drop { $0.isASCII && $0.isNumber })
        }
        let last = literals.removeLast()
        guard original.hasPrefix(literals[0]) else { return false }
        var rest = original.dropFirst(literals[0].count)
        for literal in literals.dropFirst() where !literal.isEmpty {
            guard let found = rest.range(of: literal) else { return false }
            rest = rest[found.upperBound...]
        }
        return rest.hasSuffix(last)
    }

    func restored(_ supplied: String) -> String? {
        if supplied == shown { return original }
        guard let hidden else { return supplied.contains(Self.mark) ? nil : supplied }
        guard !hidden.isEmpty else { return supplied }
        let pieces = supplied.components(separatedBy: Self.mark)
        var result = pieces[0]
        for piece in pieces.dropFirst() {
            let number = piece.prefix { $0.isASCII && $0.isNumber }
            guard let part = hidden[String(number)] else { return nil }
            result += part + piece.dropFirst(number.count)
        }
        return result
    }

    func isShown(in masked: String, beyond supplied: String) -> Bool {
        (hidden ?? [:]).values.contains { part in
            part != Self.mark && Self.count(part, in: masked) > Self.count(part, in: supplied)
        }
    }

    private static func count(_ part: String, in text: String) -> Int {
        text.components(separatedBy: part).count - 1
    }

    private static func parts(of original: String, between literals: [String]) -> [String]? {
        guard literals.count > 1, let first = literals.first, let last = literals.last, original.hasPrefix(first) else { return nil }
        var parts: [String] = [], rest = original.dropFirst(first.count)
        for literal in literals.dropFirst().dropLast() {
            guard let range = rest.range(of: literal, options: .literal) else { return nil }
            parts.append(String(rest[..<range.lowerBound]))
            rest = rest[range.upperBound...]
        }
        guard rest.hasSuffix(last) else { return nil }
        parts.append(String(rest.dropLast(last.count)))
        return parts == lastParts(of: original.dropFirst(first.count).dropLast(last.count), between: literals) ? parts : nil
    }

    private static func lastParts(of text: Substring, between literals: [String]) -> [String]? {
        var parts: [String] = [], rest = text
        for literal in literals.dropFirst().dropLast().reversed() {
            guard let range = rest.range(of: literal, options: [.literal, .backwards]) else { return nil }
            parts.append(String(rest[range.upperBound...]))
            rest = rest[..<range.lowerBound]
        }
        return Array((parts + [String(rest)]).reversed())
    }
}
