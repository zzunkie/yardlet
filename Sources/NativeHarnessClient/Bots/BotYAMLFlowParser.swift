import Foundation

struct BotYAMLFlowParser {
    private let characters: [Character]
    private let line: Int
    private var position = 0

    static func parse(_ text: String, line: Int) throws -> BotYAMLNode {
        var parser = BotYAMLFlowParser(characters: Array(text), line: line)
        let node = try parser.parseNode(inKey: false)
        parser.skipSpaces()
        guard parser.position == parser.characters.count else {
            throw BotYAMLError(line: line, message: "Unexpected text after the value")
        }
        return node
    }

    static func isBalanced(_ text: String) -> Bool {
        let characters = Array(text)
        var depth = 0
        var quote: Character?
        var offset = 0
        func startsToken(_ offset: Int) -> Bool {
            var index = offset - 1
            while index >= 0, characters[index] == " " || characters[index] == "\t" { index -= 1 }
            return index < 0 || "[{,:".contains(characters[index])
        }
        while offset < characters.count {
            let character = characters[offset]
            offset += 1
            if let open = quote {
                if open == "\"", character == "\\" { offset += 1 }
                else if character == open {
                    if open == "'", offset < characters.count, characters[offset] == "'" { offset += 1 } else { quote = nil }
                }
                continue
            }
            switch character {
            case "\"", "'": if startsToken(offset - 1) { quote = character }
            case "[", "{": depth += 1
            case "]", "}": depth -= 1
            default: break
            }
        }
        return depth <= 0 && quote == nil
    }

    static func quoted(_ characters: [Character], at start: Int, line: Int) throws -> (String, Int) {
        let quote = characters[start]
        var position = start + 1
        var text = ""
        while position < characters.count {
            let character = characters[position]
            if quote == "'" {
                if character == "'" {
                    if position + 1 < characters.count, characters[position + 1] == "'" {
                        text.append("'")
                        position += 2
                        continue
                    }
                    return (text, position + 1)
                }
                text.append(character)
                position += 1
                continue
            }
            if character == "\"" { return (text, position + 1) }
            if character == "\\", position + 1 < characters.count {
                let next = characters[position + 1]
                position += 2
                switch next {
                case "n": text.append("\n")
                case "t": text.append("\t")
                case "r": text.append("\r")
                case "0": text.append("\0")
                case "\\", "\"", "/": text.append(next)
                case "u", "U":
                    let width = next == "u" ? 4 : 8
                    guard position + width <= characters.count,
                          let code = UInt32(String(characters[position..<position + width]), radix: 16),
                          let scalar = Unicode.Scalar(code) else {
                        throw BotYAMLError(line: line, message: "Invalid escape in a quoted value")
                    }
                    text.unicodeScalars.append(scalar)
                    position += width
                default:
                    throw BotYAMLError(line: line, message: "Unknown escape “\\\(next)”")
                }
                continue
            }
            text.append(character)
            position += 1
        }
        throw BotYAMLError(line: line, message: "Unclosed quote")
    }

    private mutating func skipSpaces() {
        while position < characters.count, characters[position] == " " || characters[position] == "\t" { position += 1 }
    }

    private mutating func parseNode(inKey: Bool) throws -> BotYAMLNode {
        skipSpaces()
        guard position < characters.count else { return BotYAMLNode(value: .scalar(BotYAMLScalar(text: "")), line: line) }
        switch characters[position] {
        case "[": return try parseSequence()
        case "{": return try parseMap()
        case "\"", "'":
            let style: BotYAMLScalar.Style = characters[position] == "'" ? .singleQuoted : .doubleQuoted
            let (text, end) = try Self.quoted(characters, at: position, line: line)
            position = end
            return BotYAMLNode(value: .scalar(BotYAMLScalar(text: text, style: style)), line: line)
        case "&", "*", "!":
            throw BotYAMLError(line: line, message: "Anchors, aliases and tags are not supported")
        default:
            var text = ""
            while position < characters.count {
                let character = characters[position]
                if character == "," || character == "]" || character == "}" { break }
                if inKey, character == ":" { break }
                text.append(character)
                position += 1
            }
            return BotYAMLNode(value: .scalar(BotYAMLScalar(text: text.trimmingCharacters(in: .whitespaces))), line: line)
        }
    }

    private mutating func parseSequence() throws -> BotYAMLNode {
        position += 1
        var items: [BotYAMLNode] = []
        while true {
            skipSpaces()
            guard position < characters.count else { throw BotYAMLError(line: line, message: "Unclosed “[”") }
            if characters[position] == "]" { position += 1; break }
            items.append(try parseNode(inKey: false))
            skipSpaces()
            guard position < characters.count else { throw BotYAMLError(line: line, message: "Unclosed “[”") }
            if characters[position] == "," { position += 1; continue }
            guard characters[position] == "]" else { throw BotYAMLError(line: line, message: "Expected “,” or “]”") }
        }
        return BotYAMLNode(value: .sequence(items), line: line, isFlow: true)
    }

    private mutating func parseMap() throws -> BotYAMLNode {
        position += 1
        var entries: [BotYAMLEntry] = []
        while true {
            skipSpaces()
            guard position < characters.count else { throw BotYAMLError(line: line, message: "Unclosed “{”") }
            if characters[position] == "}" { position += 1; break }
            guard let key = try parseNode(inKey: true).scalar?.text, !key.isEmpty else {
                throw BotYAMLError(line: line, message: "Expected a key inside “{ }”")
            }
            if entries.contains(where: { $0.key == key }) {
                throw BotYAMLError(line: line, message: "“\(key)” appears twice")
            }
            skipSpaces()
            var value = BotYAMLNode(value: .scalar(BotYAMLScalar(text: "")), line: line)
            if position < characters.count, characters[position] == ":" {
                position += 1
                value = try parseNode(inKey: false)
            }
            entries.append(BotYAMLEntry(key: key, value: value, line: line))
            skipSpaces()
            guard position < characters.count else { throw BotYAMLError(line: line, message: "Unclosed “{”") }
            if characters[position] == "," { position += 1; continue }
            guard characters[position] == "}" else { throw BotYAMLError(line: line, message: "Expected “,” or “}”") }
        }
        return BotYAMLNode(value: .map(entries), line: line, isFlow: true)
    }
}
