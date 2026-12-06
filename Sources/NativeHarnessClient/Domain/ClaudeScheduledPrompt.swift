import Foundation

struct ClaudeScheduledPrompt: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case checkIn
        case task(name: String)

        var label: String {
            switch self {
            case .checkIn: L10n.string("Scheduled check-in")
            case let .task(name): L10n.format("Scheduled task: %@", name)
            }
        }
    }

    let kind: Kind
    let instructions: String

    static func text(of record: JSONValue) -> String? {
        guard record["type"]?.stringValue == "user", record["isSidechain"]?.boolValue != true,
              record["isCompactSummary"]?.boolValue != true, record["isVisibleInTranscriptOnly"]?.boolValue != true,
              record["turnCompanion"]?.boolValue != true,
              record["parent_tool_use_id"]?.stringValue?.isEmpty != false else { return nil }
        let origin = record["origin"]
        let isClaudeAppTask = origin?["kind"]?.stringValue == "task-notification"
            && origin?["subkind"]?.stringValue == "scheduled-trigger"
        guard record["turnOrigin"]?.stringValue == "scheduled" || isClaudeAppTask else { return nil }
        let content = record["message"]?["content"]
        let blocks = content?.arrayValue ?? []
        guard !blocks.contains(where: { $0["type"]?.stringValue == "tool_result" }) else { return nil }
        let text = content?.stringValue ?? blocks.compactMap {
            $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
        }.joined(separator: "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    static func reading(_ text: String) -> Self {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let close = "</scheduled-task>"
        guard trimmed.hasPrefix("<scheduled-task "), trimmed.hasSuffix(close),
              let tagEnd = trimmed.range(of: ">\n"),
              let name = attribute("name", in: trimmed[..<tagEnd.lowerBound]),
              (1...64).contains(name.count),
              name.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_-").contains($0) }),
              trimmed.range(of: "<scheduled-task", range: trimmed.index(after: trimmed.startIndex)..<trimmed.endIndex) == nil
        else { return Self(kind: .checkIn, instructions: text) }
        let body = trimmed[tagEnd.upperBound..<trimmed.index(trimmed.endIndex, offsetBy: -close.count)]
        return Self(kind: .task(name: name), instructions: body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func attribute(_ name: String, in tag: Substring) -> String? {
        guard let start = tag.range(of: " \(name)=\"") else { return nil }
        let rest = tag[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}
