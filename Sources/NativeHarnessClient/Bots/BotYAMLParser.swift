import Foundation

struct BotYAMLParser {
    struct Line {
        var number: Int
        var raw: String
        var indent: Int
        var text: String
        var comment: String?
        var isTabbed = false

        var isContent: Bool { !text.isEmpty }
        var isSequenceItem: Bool { text == "-" || text.hasPrefix("- ") }
    }

    private var lines: [Line]
    private var index = 0
    private var pendingComments: [String] = []

    static func parse(_ text: String) throws -> BotYAMLNode {
        var parser = BotYAMLParser(text: text)
        return try parser.parseDocument()
    }

    private init(text: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines: [Line] = []
        for (offset, raw) in normalized.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let raw = String(raw)
            let indent = raw.prefix { $0 == " " }.count
            let rest = raw.dropFirst(indent)
            let (body, comment) = Self.splitComment(String(rest))
            let text = body.trimmingCharacters(in: .whitespaces)
            lines.append(Line(number: offset + 1, raw: raw, indent: indent, text: text, comment: comment,
                              isTabbed: rest.first == "\t" && !text.isEmpty))
        }
        self.lines = lines
    }

    static func splitComment(_ text: String) -> (String, String?) {
        let characters = Array(text)
        var quote: Character?
        var depth = 0
        var offset = 0
        func startsToken(_ offset: Int) -> Bool {
            var index = offset - 1
            while index >= 0, characters[index] == " " || characters[index] == "\t" { index -= 1 }
            guard index >= 0 else { return true }
            switch characters[index] {
            case "[", "{": return true
            case ",": return depth > 0
            case ":": return index < offset - 1 || depth > 0
            case "-": return index < offset - 1 && characters[...index].allSatisfy { $0 == "-" || $0 == " " }
            default: return false
            }
        }
        while offset < characters.count {
            let character = characters[offset]
            if let open = quote {
                if open == "\"", character == "\\" {
                    offset += 1
                } else if character == open {
                    if open == "'", offset + 1 < characters.count, characters[offset + 1] == "'" { offset += 1 }
                    else { quote = nil }
                }
            } else if character == "\"" || character == "'" {
                if startsToken(offset) { quote = character }
            } else if character == "[" || character == "{" {
                if startsToken(offset) || depth > 0 { depth += 1 }
            } else if character == "]" || character == "}" {
                if depth > 0 { depth -= 1 }
            } else if character == "#", offset == 0 || characters[offset - 1] == " " || characters[offset - 1] == "\t" {
                let comment = String(characters[(offset + 1)...]).trimmingCharacters(in: .whitespaces)
                return (String(characters[..<offset]), comment)
            }
            offset += 1
        }
        return (text, nil)
    }

    private mutating func parseDocument() throws -> BotYAMLNode {
        if let first = try nextContent(), lines[first].text == "---" { index = first + 1 }
        guard let start = try nextContent() else { return BotYAMLNode(value: .map([]), line: 1) }
        let node: BotYAMLNode
        if lines[start].isSequenceItem {
            node = try parseSequence(indent: lines[start].indent)
        } else if Self.splitKey(lines[start].text) != nil {
            node = try parseMap(indent: lines[start].indent)
        } else {
            index = start + 1
            node = try parseValue(lines[start].text, at: start, owner: -1, allowsSequence: false)
        }
        if let extra = try nextContent(), lines[extra].text != "..." {
            throw BotYAMLError(line: lines[extra].number, message: "Unexpected indentation or content")
        }
        return node
    }

    private mutating func nextContent() throws -> Int? {
        while index < lines.count {
            let line = lines[index]
            if line.isContent {
                if line.isTabbed { throw BotYAMLError(line: line.number, message: "Indent with spaces, not tabs") }
                return index
            }
            if let comment = line.comment { pendingComments.append(comment) }
            index += 1
        }
        return nil
    }

    private mutating func takeComments() -> [String] {
        defer { pendingComments = [] }
        return pendingComments
    }

    private mutating func parseMap(indent: Int) throws -> BotYAMLNode {
        var entries: [BotYAMLEntry] = []
        let startLine = try nextContent().map { lines[$0].number } ?? 0
        while let current = try nextContent(), lines[current].indent == indent, !lines[current].isSequenceItem {
            let line = lines[current]
            guard let (key, rest) = Self.splitKey(line.text) else {
                throw BotYAMLError(line: line.number, message: "Expected “key: value”")
            }
            if entries.contains(where: { $0.key == key }) {
                throw BotYAMLError(line: line.number, message: "“\(key)” appears twice")
            }
            let comments = takeComments()
            index = current + 1
            let value = try parseValue(rest, at: current, owner: indent, allowsSequence: true)
            entries.append(BotYAMLEntry(key: key, value: value, line: line.number, comments: comments,
                                        trailingComment: line.comment))
        }
        if let current = try nextContent(), lines[current].indent > indent {
            throw BotYAMLError(line: lines[current].number, message: "Unexpected indentation")
        }
        if let current = try nextContent(), lines[current].indent == indent, lines[current].isSequenceItem {
            throw BotYAMLError(line: lines[current].number, message: "A list item cannot follow a key here")
        }
        return BotYAMLNode(value: .map(entries), line: startLine)
    }

    private mutating func parseSequence(indent: Int) throws -> BotYAMLNode {
        var items: [BotYAMLNode] = []
        let startLine = try nextContent().map { lines[$0].number } ?? 0
        while let current = try nextContent(), lines[current].indent == indent, lines[current].isSequenceItem {
            let line = lines[current]
            let comments = takeComments()
            let afterDash = line.text.dropFirst()
            let content = afterDash.trimmingCharacters(in: .whitespaces)
            let column = indent + 1 + afterDash.prefix { $0 == " " }.count
            var item: BotYAMLNode
            if content.isEmpty {
                index = current + 1
                item = try parseValue("", at: current, owner: indent, allowsSequence: false)
            } else if content == "-" || content.hasPrefix("- ") || Self.splitKey(content) != nil {
                lines[current].indent = column
                lines[current].text = content
                item = content == "-" || content.hasPrefix("- ")
                    ? try parseSequence(indent: column) : try parseMap(indent: column)
            } else {
                index = current + 1
                item = try parseValue(content, at: current, owner: indent, allowsSequence: false)
                item.trailingComment = line.comment
            }
            item.line = line.number
            item.comments = comments + item.comments
            items.append(item)
        }
        if let current = try nextContent(), lines[current].indent > indent {
            throw BotYAMLError(line: lines[current].number, message: "Unexpected indentation")
        }
        return BotYAMLNode(value: .sequence(items), line: startLine)
    }

    private mutating func parseValue(_ rest: String, at lineIndex: Int, owner: Int, allowsSequence: Bool) throws -> BotYAMLNode {
        let number = lines[lineIndex].number
        if rest.isEmpty {
            guard let next = try nextContent() else { return BotYAMLNode(value: .scalar(BotYAMLScalar(text: "")), line: number) }
            let line = lines[next]
            if line.indent > owner {
                if line.isSequenceItem { return try parseSequence(indent: line.indent) }
                if Self.splitKey(line.text) != nil { return try parseMap(indent: line.indent) }
                index = next + 1
                return try parseValue(line.text, at: next, owner: owner, allowsSequence: false)
            }
            if allowsSequence, line.indent == owner, line.isSequenceItem {
                return try parseSequence(indent: owner)
            }
            return BotYAMLNode(value: .scalar(BotYAMLScalar(text: "")), line: number)
        }
        if let first = rest.first, first == "|" || first == ">" {
            return try parseBlockScalar(header: rest, line: number, owner: owner)
        }
        if let first = rest.first, first == "[" || first == "{" {
            var text = rest
            while !BotYAMLFlowParser.isBalanced(text) {
                guard index < lines.count else { throw BotYAMLError(line: number, message: "Unclosed “\(first)”") }
                text += " " + lines[index].text
                index += 1
            }
            var node = try BotYAMLFlowParser.parse(text, line: number)
            node.line = number
            return node
        }
        if let first = rest.first, first == "&" || first == "*" || first == "!" {
            throw BotYAMLError(line: number, message: "Anchors, aliases and tags are not supported")
        }
        if let first = rest.first, first == "\"" || first == "'" {
            var node = try BotYAMLFlowParser.parse(rest, line: number)
            node.line = number
            return node
        }
        var text = rest
        while index < lines.count {
            let line = lines[index]
            if !line.isContent { break }
            guard line.indent > owner, !line.isSequenceItem else { break }
            if Self.splitKey(line.text) != nil, owner >= 0 { break }
            text += " " + line.text
            index += 1
        }
        return BotYAMLNode(value: .scalar(BotYAMLScalar(text: text)), line: number)
    }

    private mutating func parseBlockScalar(header: String, line: Int, owner: Int) throws -> BotYAMLNode {
        let folded = header.first == ">"
        var chomp: Character = " "
        var explicitIndent: Int?
        for character in header.dropFirst() {
            if character == "-" || character == "+" { chomp = character }
            else if let digit = character.wholeNumberValue, digit > 0 { explicitIndent = digit }
            else if character != " " { throw BotYAMLError(line: line, message: "Unexpected “\(character)” after the block mark") }
        }
        var body: [String] = []
        var contentIndent = explicitIndent.map { max(owner, 0) + $0 }
        while index < lines.count {
            let raw = lines[index].raw
            let blank = raw.trimmingCharacters(in: .whitespaces).isEmpty
            let indent = raw.prefix { $0 == " " }.count
            if !blank {
                if contentIndent == nil {
                    guard indent > owner else { break }
                    contentIndent = indent
                }
                guard let needed = contentIndent, indent >= needed else { break }
                body.append(String(raw.dropFirst(needed)))
            } else {
                body.append("")
            }
            index += 1
        }
        var trailing = 0
        while body.last == "" { body.removeLast(); trailing += 1 }
        var text = folded ? Self.fold(body) : body.joined(separator: "\n")
        if !body.isEmpty {
            switch chomp {
            case "-": break
            case "+": text += String(repeating: "\n", count: trailing + 1)
            default: text += "\n"
            }
        }
        return BotYAMLNode(value: .scalar(BotYAMLScalar(text: text, style: folded ? .folded : .literal)), line: line)
    }

    private static func fold(_ lines: [String]) -> String {
        var result = ""
        var blanks = 0
        for line in lines {
            if line.isEmpty { blanks += 1; continue }
            if !result.isEmpty { result += blanks > 0 ? String(repeating: "\n", count: blanks) : " " }
            result += line
            blanks = 0
        }
        return result
    }

    static func splitKey(_ text: String) -> (String, String)? {
        guard let first = text.first, first != "[", first != "{", first != "#", !text.hasPrefix("- "), text != "-" else {
            return nil
        }
        if first == "\"" || first == "'" {
            guard let (key, end) = try? BotYAMLFlowParser.quoted(Array(text), at: 0, line: 0) else { return nil }
            let after = String(Array(text)[end...]).trimmingCharacters(in: .whitespaces)
            guard after.hasPrefix(":"), after.count == 1 || after.dropFirst().first == " " else { return nil }
            return (key, after.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        for (offset, character) in text.enumerated() {
            if character == ":" {
                let next = text.dropFirst(offset + 1).first
                if next == nil || next == " " {
                    let key = String(text.prefix(offset)).trimmingCharacters(in: .whitespaces)
                    guard !key.isEmpty else { return nil }
                    return (key, String(text.dropFirst(offset + 1)).trimmingCharacters(in: .whitespaces))
                }
            }
        }
        return nil
    }
}
