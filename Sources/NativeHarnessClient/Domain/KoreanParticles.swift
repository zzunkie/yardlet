import Foundation

enum KoreanParticles {
    private enum Sound {
        case open, rieul, closed
    }

    private static let marks: [(mark: [Character], closed: String, open: String)] = [
        ("을(를)", "을", "를"), ("를(을)", "을", "를"), ("이(가)", "이", "가"), ("가(이)", "이", "가"),
        ("은(는)", "은", "는"), ("는(은)", "은", "는"), ("과(와)", "과", "와"), ("와(과)", "과", "와"),
        ("(으)로", "으로", "로"), ("(이)", "이", "")
    ].map { (Array($0.0), $0.1, $0.2) }

    private static let spokenNames: [String: Sound] = [
        "Codex": .open, "Claude": .open, "Claude Code": .open, "Muse Code": .open, "OpenCode": .open, "Cursor Agent": .open,
        "Antigravity CLI": .open, "Kimi Code": .open, "Grok Build": .open, "Hermes Agent": .open, "Kiro CLI": .open,
        "Pi": .open, "Gemini": .open, "Grok": .closed
    ]

    static func fitted(_ template: String, _ arguments: [CVarArg], locale: Locale = .current) -> String {
        guard template.utf8.contains(UInt8(ascii: "(")), template.contains("%") else { return template }
        let characters = Array(template)
        var words = "", sound: Sound?, next = 0, place = 0
        while place < characters.count {
            if let (mark, closed, open) = marks.first(where: { characters[place...].starts(with: $0.mark) }) {
                if let sound {
                    words += sound == .open || sound == .rieul && mark.starts(with: "(으)") ? open : closed
                } else {
                    words += String(mark)
                }
                sound = nil
                place += mark.count
            } else if characters[place] == "%" {
                let end = specifierEnd(characters, from: place)
                let specifier = String(characters[place..<end])
                words += specifier
                place = end
                sound = specifier == "%%" ? nil : filled(specifier, arguments, next: &next, locale: locale).flatMap(ending)
            } else {
                let character = characters[place]
                words.append(character)
                if !isSkipped(character) { sound = Self.sound(character) }
                place += 1
            }
        }
        return words
    }

    private static func specifierEnd(_ characters: [Character], from start: Int) -> Int {
        var end = start + 1
        while end < characters.count, "0123456789$.+-# hlqLzjt".contains(characters[end]) { end += 1 }
        return min(end + 1, characters.count)
    }

    private static func filled(_ specifier: String, _ arguments: [CVarArg], next: inout Int, locale: Locale) -> String? {
        var plain = specifier, index = next
        if let dollar = specifier.firstIndex(of: "$"), let position = Int(specifier[..<dollar].dropFirst()) {
            index = position - 1
            plain = "%" + specifier[specifier.index(after: dollar)...]
        } else {
            next += 1
        }
        guard arguments.indices.contains(index) else { return nil }
        return String(format: plain, locale: locale, arguments: [arguments[index]])
    }

    private static func ending(_ text: String) -> Sound? {
        spokenNames[text] ?? text.last { !isSkipped($0) }.flatMap(sound)
    }

    private static func isSkipped(_ character: Character) -> Bool {
        character.isWhitespace || "”’\"'」』〉》)]}>".contains(character)
    }

    private static func sound(_ character: Character) -> Sound? {
        if let digit = character.wholeNumberValue, character.isASCII {
            return [2, 4, 5, 9].contains(digit) ? .open : [1, 7, 8].contains(digit) ? .rieul : .closed
        }
        let scalars = String(character).precomposedStringWithCanonicalMapping.unicodeScalars
        guard scalars.count == 1, let value = scalars.first?.value, (0xAC00...0xD7A3).contains(value) else { return nil }
        return switch (value - 0xAC00) % 28 {
        case 0: .open
        case 8: .rieul
        default: .closed
        }
    }
}
