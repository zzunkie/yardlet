import Foundation

enum BotYAMLSerializer {
    static func serialize(_ node: BotYAMLNode) -> String {
        var lines: [String] = []
        switch node.value {
        case let .map(entries) where !node.isFlow && !entries.isEmpty:
            emit(entries, indent: 0, into: &lines)
        case let .sequence(items) where !node.isFlow && !items.isEmpty:
            emit(items, indent: 0, into: &lines)
        default:
            lines.append(contentsOf: node.comments.map { "# \($0)" })
            if let block = blockScalar(node, indent: 0) {
                lines.append(block.header)
                lines.append(contentsOf: block.body)
            } else {
                lines.append(inline(node))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func emit(_ entries: [BotYAMLEntry], indent: Int, into lines: inout [String]) {
        let pad = String(repeating: " ", count: indent)
        for entry in entries {
            lines.append(contentsOf: (entry.comments + entry.value.comments).map { "\(pad)# \($0)" })
            let key = plainKey(entry.key) ? entry.key : doubleQuoted(entry.key)
            let comment = (entry.trailingComment ?? entry.value.trailingComment).map { "  # \($0)" } ?? ""
            let value = entry.value
            if let block = blockScalar(value, indent: indent + 2) {
                lines.append("\(pad)\(key): \(block.header)\(comment)")
                lines.append(contentsOf: block.body)
                continue
            }
            switch value.value {
            case let .map(children) where !value.isFlow && !children.isEmpty:
                lines.append("\(pad)\(key):\(comment)")
                emit(children, indent: indent + 2, into: &lines)
            case let .sequence(items) where !value.isFlow && !items.isEmpty:
                lines.append("\(pad)\(key):\(comment)")
                emit(items, indent: indent + 2, into: &lines)
            default:
                let text = inline(value)
                lines.append(text.isEmpty ? "\(pad)\(key):\(comment)" : "\(pad)\(key): \(text)\(comment)")
            }
        }
    }

    private static func emit(_ items: [BotYAMLNode], indent: Int, into lines: inout [String]) {
        let pad = String(repeating: " ", count: indent)
        for item in items {
            lines.append(contentsOf: item.comments.map { "\(pad)# \($0)" })
            let comment = item.trailingComment.map { "  # \($0)" } ?? ""
            if let block = blockScalar(item, indent: indent + 2) {
                lines.append("\(pad)- \(block.header)\(comment)")
                lines.append(contentsOf: block.body)
                continue
            }
            var nested: [String] = []
            switch item.value {
            case let .map(children) where !item.isFlow && !children.isEmpty:
                emit(children, indent: indent + 2, into: &nested)
            case let .sequence(children) where !item.isFlow && !children.isEmpty:
                emit(children, indent: indent + 2, into: &nested)
            default:
                let text = inline(item)
                lines.append(text.isEmpty ? "\(pad)-\(comment)" : "\(pad)- \(text)\(comment)")
                continue
            }
            let inner = String(repeating: " ", count: indent + 2)
            guard let first = nested.firstIndex(where: { !$0.hasPrefix("\(inner)#") }) else { continue }
            lines.append(contentsOf: nested[..<first].map { pad + $0.dropFirst(indent + 2) })
            lines.append("\(pad)- " + nested[first].dropFirst(indent + 2))
            lines.append(contentsOf: nested[(first + 1)...])
        }
    }

    private static func blockScalar(_ node: BotYAMLNode, indent: Int) -> (header: String, body: [String])? {
        guard let scalar = node.scalar, scalar.text.contains("\n") || scalar.style == .literal || scalar.style == .folded
        else { return nil }
        var content = scalar.text
        var trailing = 0
        while content.hasSuffix("\n") { content.removeLast(); trailing += 1 }
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, let lead = first.first, lead != " ", lead != "\t",
              !lines.contains(where: { $0.first == "\t" }),
              !lines.contains(where: { !$0.isEmpty && $0.trimmingCharacters(in: .whitespaces).isEmpty }),
              !content.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\n" && $0 != "\t") || $0.value == 0x7F })
        else { return nil }
        let header = trailing == 0 ? "|-" : trailing == 1 ? "|" : "|+"
        let pad = String(repeating: " ", count: indent)
        var body = content.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : pad + $0 }
        if trailing > 1 { body.append(contentsOf: Array(repeating: "", count: trailing - 1)) }
        return (header, body)
    }

    static func inline(_ node: BotYAMLNode, inFlow: Bool = false) -> String {
        switch node.value {
        case let .scalar(scalar):
            return scalarText(scalar, inFlow: inFlow)
        case let .map(entries):
            let parts = entries.map { entry in
                let key = plainKey(entry.key, inFlow: true) ? entry.key : doubleQuoted(entry.key)
                return "\(key): \(inline(entry.value, inFlow: true))"
            }
            return "{" + parts.joined(separator: ", ") + "}"
        case let .sequence(items):
            return "[" + items.map { inline($0, inFlow: true) }.joined(separator: ", ") + "]"
        }
    }

    private static func scalarText(_ scalar: BotYAMLScalar, inFlow: Bool) -> String {
        if scalar.style == .plain, scalar.isNull { return scalar.text.isEmpty ? (inFlow ? "null" : "") : scalar.text }
        switch scalar.style {
        case .plain where isPlainSafe(scalar.text, inFlow: inFlow):
            return scalar.text
        case .singleQuoted where !scalar.text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }):
            return "'" + scalar.text.replacingOccurrences(of: "'", with: "''") + "'"
        default:
            return doubleQuoted(scalar.text)
        }
    }

    static func isPlainSafe(_ text: String, inFlow: Bool) -> Bool {
        guard let first = text.first, let last = text.last, !first.isWhitespace, !last.isWhitespace, last != ":" else {
            return false
        }
        if "?:,[]{}#&*!|>'\"%@`".contains(first) { return false }
        if first == "-", text.count == 1 || text.dropFirst().first == " " { return false }
        if text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return false }
        if text.contains(": ") || text.contains(" #") { return false }
        if inFlow, text.contains(where: { ",[]{}'\"".contains($0) }) { return false }
        return true
    }

    static func readsAsNonString(_ text: String) -> Bool {
        let scalar = BotYAMLScalar(text: text)
        return scalar.isNull || scalar.bool != nil || scalar.int != nil || Double(text) != nil
    }

    private static func plainKey(_ key: String, inFlow: Bool = false) -> Bool {
        isPlainSafe(key, inFlow: inFlow) && !key.contains(":")
    }

    static func doubleQuoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            default:
                if scalar.value < 0x20 {
                    result += String(format: "\\u%04X", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }
}
