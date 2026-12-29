import Foundation

enum TranscriptAutolink {
    static func apply(to text: AttributedString) -> AttributedString {
        let words = String(text.characters)
        guard mayHoldAddress(words) else { return text }
        let characters = Array(words)
        var indices: [AttributedString.Index] = []
        var result = text
        var position = 0
        var openParentheses = 0
        while position < characters.count {
            guard let found = address(in: characters, at: position, insideParentheses: openParentheses > 0) else {
                if characters[position] == "(" {
                    openParentheses += 1
                } else if characters[position] == ")", openParentheses > 0 {
                    openParentheses -= 1
                }
                position += 1
                continue
            }
            if indices.isEmpty { indices = Array(text.characters.indices) + [text.endIndex] }
            guard indices.count == characters.count + 1 else { return text }
            let range = indices[found.range.lowerBound]..<indices[found.range.upperBound]
            if text[range].runs.allSatisfy({ $0.link == nil && !($0.inlinePresentationIntent?.contains(.code) ?? false) }),
               let url = URL(string: found.destination) {
                result[range].link = url
            }
            position = found.range.upperBound
        }
        return result
    }

    private struct Found {
        var range: Range<Int>
        var destination: String
    }

    private static func mayHoldAddress(_ text: String) -> Bool {
        text.contains("://") || text.contains("www.") || text.contains("@")
    }

    private static func address(in characters: [Character], at start: Int, insideParentheses: Bool) -> Found? {
        if let found = urlAddress(in: characters, at: start, insideParentheses: insideParentheses) { return found }
        return emailAddress(in: characters, at: start)
    }

    private static func startsAfterBoundary(_ characters: [Character], _ start: Int) -> Bool {
        guard start > 0 else { return true }
        let previous = characters[start - 1]
        return previous.isWhitespace || "*_~(".contains(previous) || isCJKPunctuation(previous)
    }

    private static func urlAddress(in characters: [Character], at start: Int, insideParentheses: Bool) -> Found? {
        guard startsAfterBoundary(characters, start) else { return nil }
        let rest = characters[start...]
        let prefix: String
        let isWWW: Bool
        if let scheme = ["https://", "http://", "ftp://"].first(where: { hasPrefix(rest, $0) }) {
            prefix = scheme
            isWWW = false
        } else if hasPrefix(rest, "www.") {
            prefix = "www."
            isWWW = true
        } else {
            return nil
        }
        let domainStart = start + prefix.count
        var domainEnd = domainStart
        while domainEnd < characters.count, isDomainCharacter(characters[domainEnd]) { domainEnd += 1 }
        let domain = String(characters[domainStart..<domainEnd])
        guard validDomain(domain, needsPeriod: isWWW) else { return nil }
        let end = trimmedEnd(characters, start: start,
                              end: pathEnd(characters, domainEnd: domainEnd, insideParentheses: insideParentheses))
        guard end > domainStart else { return nil }
        let matched = String(characters[start..<end])
        let destination = isWWW ? "http://" + matched : matched
        return Found(range: start..<end, destination: encoded(destination))
    }

    private static func emailAddress(in characters: [Character], at start: Int) -> Found? {
        guard isEmailLocalCharacter(characters[start]),
              start == 0 || !isEmailLocalCharacter(characters[start - 1]) else { return nil }
        var at = start
        while at < characters.count, isEmailLocalCharacter(characters[at]) { at += 1 }
        guard at < characters.count, characters[at] == "@", at > start else { return nil }
        var end = at + 1
        while end < characters.count, characters[end].isASCII,
              characters[end].isLetter || characters[end].isNumber || "-_.".contains(characters[end]) { end += 1 }
        while end > at + 1, characters[end - 1] == "." { end -= 1 }
        let domain = String(characters[(at + 1)..<end])
        guard domain.contains("."), let last = domain.last, last != "-", last != "_",
              !domain.split(separator: ".", omittingEmptySubsequences: false).contains(where: \.isEmpty) else { return nil }
        let matched = String(characters[start..<end])
        return Found(range: start..<end, destination: encoded("mailto:" + matched))
    }

    private static func hasPrefix(_ characters: ArraySlice<Character>, _ prefix: String) -> Bool {
        guard characters.count >= prefix.count else { return false }
        return zip(characters, prefix).allSatisfy { $0.lowercased() == String($1) }
    }

    private static func isDomainCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "-" || character == "_" || character == "."
    }

    private static func isEmailLocalCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || ".-_+".contains(character))
    }

    private static func validDomain(_ domain: String, needsPeriod: Bool) -> Bool {
        let trimmed = domain.hasSuffix(".") ? String(domain.dropLast()) : domain
        let segments = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !trimmed.isEmpty, !segments.contains(where: \.isEmpty) else { return false }
        if needsPeriod, segments.count < 2 { return false }
        return !segments.suffix(2).contains { $0.contains("_") }
    }

    private static func pathEnd(_ characters: [Character], domainEnd: Int, insideParentheses: Bool) -> Int {
        guard domainEnd < characters.count, ":/?#".contains(characters[domainEnd]) else { return domainEnd }
        var end = domainEnd
        var depth = 0
        while end < characters.count {
            let character = characters[end]
            if character.isWhitespace || character == "<" || isCJKPunctuation(character) { break }
            if character == "(" {
                depth += 1
            } else if character == ")" {
                if depth > 0 {
                    depth -= 1
                } else if insideParentheses {
                    break
                }
            }
            end += 1
        }
        return end
    }

    private static func isCJKPunctuation(_ character: Character) -> Bool {
        guard !character.isLetter, !character.isNumber, let scalar = character.unicodeScalars.first else { return false }
        return (0x3000...0x303F).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
    }

    private static func trimmedEnd(_ characters: [Character], start: Int, end: Int) -> Int {
        var end = end
        while end > start {
            let last = characters[end - 1]
            if "?!.,:*_~'\"".contains(last) {
                end -= 1
            } else if last == ")" {
                let link = characters[start..<end]
                let opening = link.filter { $0 == "(" }.count
                let closing = link.filter { $0 == ")" }.count
                guard closing > opening else { break }
                end -= 1
            } else if last == ";" {
                var cursor = end - 2
                while cursor > start, characters[cursor].isASCII, characters[cursor].isLetter || characters[cursor].isNumber {
                    cursor -= 1
                }
                end = cursor >= start && characters[cursor] == "&" && cursor < end - 2 ? cursor : end - 1
            } else {
                break
            }
        }
        return end
    }

    private static func encoded(_ destination: String) -> String {
        let escaped = destination.replacingOccurrences(of: "%(?![0-9A-Fa-f]{2})", with: "%25", options: .regularExpression)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
        return escaped.addingPercentEncoding(withAllowedCharacters: allowed) ?? destination
    }
}
