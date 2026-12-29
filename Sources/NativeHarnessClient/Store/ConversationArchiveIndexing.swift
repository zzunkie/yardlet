import Foundation

enum ConversationArchiveIndexing {
    static let maxToolArgumentBytes = 384
    static let maxLineBytes = 160
    private static let failedStatuses: Set<String> = ["failed", "error", "declined"]

    static func searchableText(
        kind: ConversationArchiveItemKind,
        payload: ConversationArchivePayload,
        text: String,
        keyArguments: String? = nil
    ) -> String {
        switch kind {
        case .reasoning: ""
        case .toolCall: toolCallText(payload, keyArguments: keyArguments)
        default: text
        }
    }

    static func derivedText(kind: ConversationArchiveItemKind, payload: ConversationArchivePayload) -> String {
        switch kind {
        case .reasoning: ""
        case .toolCall: toolCallText(payload)
        case .userMessage:
            join([payload.text.map(YardletContextEnvelope.personText)] + attachmentParts(payload.attachments))
        case .compaction: payload.text ?? "context compaction"
        case .usageLimit: payload.text ?? "usage limit"
        default: payload.text ?? ""
        }
    }

    static func storedText(_ text: String, kind: ConversationArchiveItemKind, payload: ConversationArchivePayload) -> String? {
        text == derivedText(kind: kind, payload: payload) ? nil : text
    }

    static func toolCallText(_ payload: ConversationArchivePayload, keyArguments: String? = nil) -> String {
        var parts: [String?] = []
        if let call = payload.toolCall {
            parts.append(call.toolName)
            parts.append(keyArguments ?? call.arguments.map(Self.keyArguments))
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
        let values: [String]
        if let object = try? JSONDecoder().decode([String: JSONValue].self, from: Data(arguments.utf8)) {
            values = object.sorted { $0.key < $1.key }.compactMap { _, value -> String? in
                switch value {
                case let .string(text): firstLine(text)
                case let .integer(number): String(number)
                case let .number(number): String(number)
                case .object, .array, .bool, .null: nil
                }
            }
        } else {
            var kept: [String] = [], used = 0
            for line in lines(arguments) where used < maxToolArgumentBytes {
                kept.append(ConversationArchiveTruncation.prefixUTF8(line, maxBytes: maxLineBytes))
                used += kept[kept.count - 1].utf8.count + 1
            }
            values = kept
        }
        return ConversationArchiveTruncation.prefixUTF8(values.joined(separator: "\n"), maxBytes: maxToolArgumentBytes)
    }

    private static func firstLine(_ text: String) -> String? {
        lines(text).first { _ in true }.map { ConversationArchiveTruncation.prefixUTF8($0, maxBytes: maxLineBytes) }
    }

    private static func lines(_ text: String) -> some Sequence<String> {
        text.split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }
}
