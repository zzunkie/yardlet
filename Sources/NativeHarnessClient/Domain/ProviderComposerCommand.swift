import Foundation

struct ProviderComposerCommand: Codable, Equatable, Identifiable, Sendable {
    let name: String
    let description: String
    let argumentHint: String
    var aliases: [String]? = nil
    var builtin: Bool? = nil
    var title: String? = nil
    var group: String? = nil

    var id: String { name }
    var invocation: String { "/\(name)" }
    var displayTitle: String { title ?? invocation }

    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty
            && !name.unicodeScalars.contains {
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
            }
            && !name.contains("/")
    }
}

enum ComposerCommands {
    static func query(in text: String) -> String? {
        let content = text.drop(while: \.isWhitespace)
        guard content.first == "/" else { return nil }
        let query = String(content.dropFirst())
        guard query.isEmpty || ProviderComposerCommand.isValidName(query) else { return nil }
        return query
    }

    static func matching(_ commands: [ProviderComposerCommand], query: String) -> [ProviderComposerCommand] {
        guard !query.isEmpty else { return commands }
        let query = query.lowercased()
        func rank(_ command: ProviderComposerCommand) -> Int? {
            let name = command.name.lowercased()
            if name == query { return 0 }
            if name.hasPrefix(query) { return 1 }
            let aliases = (command.aliases ?? []).map { $0.lowercased() }
            if aliases.contains(query) { return 2 }
            if aliases.contains(where: { $0.hasPrefix(query) }) { return 3 }
            if let title = command.title?.lowercased() {
                let words = title.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
                if title.hasPrefix(query) || words.contains(where: { $0.hasPrefix(query) }) { return 4 }
                if title.contains(query) || name.contains(query) { return 5 }
                return nil
            }
            if command.description.localizedCaseInsensitiveContains(query) { return 4 }
            return nil
        }
        var groupOrder: [String: Int] = [:]
        for command in commands where groupOrder[command.group ?? ""] == nil {
            groupOrder[command.group ?? ""] = groupOrder.count
        }
        return commands.enumerated().compactMap { index, command -> (Int, Int, Int, ProviderComposerCommand)? in
            rank(command).map { (groupOrder[command.group ?? ""] ?? 0, $0, index, command) }
        }.sorted {
            if $0.0 != $1.0 { return $0.0 < $1.0 }
            return $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 < $1.1
        }.map { $0.3 }
    }

    static func inserting(_ command: ProviderComposerCommand, in text: String) -> String {
        guard ProviderComposerCommand.isValidName(command.name) else { return text }
        let content = text.drop(while: \.isWhitespace)
        if content.first == "/" {
            let end = content.firstIndex(where: \.isWhitespace) ?? text.endIndex
            let name = String(content[content.index(after: content.startIndex)..<end])
            if name.isEmpty || ProviderComposerCommand.isValidName(name) {
                var result = text
                result.replaceSubrange(content.startIndex..<end, with: command.invocation)
                if end == text.endIndex { result.append(" ") }
                return result
            }
        }
        return command.invocation + " " + text
    }
}
