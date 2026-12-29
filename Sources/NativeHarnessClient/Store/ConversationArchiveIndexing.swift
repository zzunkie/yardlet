import Foundation

enum ConversationArchiveIndexing {
    static let maxToolArgumentBytes = 384
    static let maxLineBytes = 160
    private static let failedStatuses: Set<String> = ["failed", "error", "declined"]

    static func searchableText(
        kind: ConversationArchiveItemKind,
        payload: ConversationArchivePayload,
        text: String
    ) -> String {
        switch kind {
        case .reasoning: ""
        case .toolCall: toolCallText(payload)
        default: text
        }
    }

    static func toolCallText(_ payload: ConversationArchivePayload) -> String {
        var parts: [String?] = []
        if let call = payload.toolCall {
            parts.append(call.toolName)
            parts.append(call.arguments.map(keyArguments))
            if isFailed(call, metadata: payload.metadata) {
                parts.append(call.output.flatMap(firstLine))
            }
        }
        return join(parts + attachmentParts(payload.attachments))
    }

    static func isFailed(_ call: ConversationArchiveToolCall, metadata: [String: String]?) -> Bool {
        if let status = call.status?.lowercased(), failedStatuses.contains(status) { return true }
        if metadata?["outcome"]?.lowercased() == "failed" { return true }
        if let exitCode = metadata?["exitCode"], exitCode != "0" { return true }
        return false
    }

    static func attachmentParts(_ attachments: [ConversationArchiveAttachment]?) -> [String?] {
        guard let attachments else { return [] }
        return attachments.flatMap { [$0.name, $0.location] }
    }

    static func join(_ parts: [String?]) -> String {
        parts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    static func keyArguments(_ arguments: String) -> String {
        guard let object = try? JSONDecoder().decode([String: JSONValue].self, from: Data(arguments.utf8)) else {
            return firstLine(arguments) ?? ""
        }
        let values = object.sorted { $0.key < $1.key }.compactMap { _, value -> String? in
            switch value {
            case let .string(text): firstLine(text)
            case let .integer(number): String(number)
            case let .number(number): String(number)
            case .object, .array, .bool, .null: nil
            }
        }
        return ConversationArchiveTruncation.prefixUTF8(values.joined(separator: "\n"), maxBytes: maxToolArgumentBytes)
    }

    private static func firstLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.contains { $0.isLetter || $0.isNumber } }
        return line.map { ConversationArchiveTruncation.prefixUTF8($0, maxBytes: maxLineBytes) }
    }
}
