import Foundation

struct BotYAMLError: Error, Equatable, Sendable {
    var line: Int
    var message: String
}

struct BotYAMLScalar: Equatable, Sendable {
    enum Style: Equatable, Sendable { case plain, singleQuoted, doubleQuoted, literal, folded }

    var text: String
    var style: Style = .plain

    var isNull: Bool {
        style == .plain && ["", "~", "null", "Null", "NULL"].contains(text)
    }

    var bool: Bool? {
        guard style == .plain else { return nil }
        switch text {
        case "true", "True", "TRUE": return true
        case "false", "False", "FALSE": return false
        default: return nil
        }
    }

    var int: Int? {
        guard style == .plain else { return nil }
        return Int(text)
    }
}

struct BotYAMLEntry: Equatable, Sendable {
    var key: String
    var value: BotYAMLNode
    var line: Int = 0
    var comments: [String] = []
    var trailingComment: String?
}

struct BotYAMLNode: Equatable, Sendable {
    enum Value: Equatable, Sendable {
        case scalar(BotYAMLScalar)
        case map([BotYAMLEntry])
        case sequence([BotYAMLNode])
    }

    var value: Value
    var line: Int = 0
    var isFlow = false
    var comments: [String] = []
    var trailingComment: String?

    static let null = BotYAMLNode(value: .scalar(BotYAMLScalar(text: "")))

    static func string(_ text: String) -> BotYAMLNode {
        let style: BotYAMLScalar.Style = BotYAMLSerializer.readsAsNonString(text) ? .doubleQuoted : .plain
        return BotYAMLNode(value: .scalar(BotYAMLScalar(text: text, style: style)))
    }

    static func bool(_ value: Bool) -> BotYAMLNode {
        BotYAMLNode(value: .scalar(BotYAMLScalar(text: value ? "true" : "false")))
    }

    static func int(_ value: Int) -> BotYAMLNode {
        BotYAMLNode(value: .scalar(BotYAMLScalar(text: String(value))))
    }

    static func map(_ entries: [(String, BotYAMLNode)], flow: Bool = false) -> BotYAMLNode {
        BotYAMLNode(value: .map(entries.map { BotYAMLEntry(key: $0.0, value: $0.1) }), isFlow: flow)
    }

    static func sequence(_ items: [BotYAMLNode], flow: Bool = false) -> BotYAMLNode {
        BotYAMLNode(value: .sequence(items), isFlow: flow)
    }

    var scalar: BotYAMLScalar? {
        if case let .scalar(scalar) = value { return scalar }
        return nil
    }

    var entries: [BotYAMLEntry]? {
        if case let .map(entries) = value { return entries }
        return nil
    }

    var items: [BotYAMLNode]? {
        if case let .sequence(items) = value { return items }
        return nil
    }

    var isNull: Bool { scalar?.isNull ?? false }

    var string: String? {
        guard let scalar, !scalar.isNull else { return nil }
        return scalar.text
    }

    subscript(key: String) -> BotYAMLNode? {
        entries?.first { $0.key == key }?.value
    }

    func entry(_ key: String) -> BotYAMLEntry? {
        entries?.first { $0.key == key }
    }

    mutating func set(_ key: String, _ node: BotYAMLNode?) {
        var entries = entries ?? []
        if let index = entries.firstIndex(where: { $0.key == key }) {
            if let node {
                var replacement = node
                if replacement.comments.isEmpty { replacement.comments = entries[index].value.comments }
                entries[index].value = replacement
            } else {
                entries.remove(at: index)
            }
        } else if let node {
            entries.append(BotYAMLEntry(key: key, value: node))
        }
        value = .map(entries)
    }

    var canonical: String {
        switch value {
        case let .scalar(scalar):
            if scalar.style == .plain {
                if scalar.isNull { return "n" }
                if let flag = scalar.bool { return flag ? "b1" : "b0" }
                if let number = scalar.int { return "i\(number)" }
            }
            return "s" + BotYAMLSerializer.doubleQuoted(scalar.text)
        case let .map(entries):
            let parts = entries.sorted { $0.key < $1.key }
                .map { BotYAMLSerializer.doubleQuoted($0.key) + ":" + $0.value.canonical }
            return "{" + parts.joined(separator: ",") + "}"
        case let .sequence(items):
            return "[" + items.map(\.canonical).joined(separator: ",") + "]"
        }
    }

    func isSameContent(as other: BotYAMLNode) -> Bool {
        canonical == other.canonical
    }
}
