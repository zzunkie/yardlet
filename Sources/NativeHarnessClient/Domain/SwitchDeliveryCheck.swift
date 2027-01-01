import Foundation

enum SwitchDeliveryVerdict: String, Codable, Equatable, Sendable {
    case notDelivered
    case deliveredWithoutReply
    case replied
    case uncertain
}

enum SwitchDeliveryCheck {
    static func canCheck(_ harness: HarnessKind) -> Bool {
        harness == .claudeCode || harness == .codex || harness == .antigravityCLI
    }

    static func confirmsSwitch(_ payload: HarnessEventPayload) -> Bool {
        switch payload {
        case .assistantDelta, .reasoningDelta, .activityStarted, .assistantMessageCompleted, .reasoningCompleted: true
        default: false
        }
    }

    static func fingerprint(_ text: String) -> String {
        let normalized = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash) + ":\(normalized.utf8.count)"
    }

    static func claude(savedRequest: [TranscriptEntry]?, hasReply: Bool) -> SwitchDeliveryVerdict {
        guard savedRequest != nil else { return .notDelivered }
        return hasReply ? .replied : .deliveredWithoutReply
    }

    static let clockSlack: TimeInterval = 2

    static func codex(_ state: CodexTaskState, since date: Date, fingerprint: String) -> SwitchDeliveryVerdict {
        guard let turns = state.thread?.turns else { return .uncertain }
        for turn in turns {
            guard let started = turn.startedAt, isRecent(started, since: date) else { continue }
            let texts = turn.items.compactMap { item -> String? in
                guard case let .userMessage(message) = item.content else { return nil }
                return message.content.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            }
            guard texts.contains(where: { Self.fingerprint($0) == fingerprint }) else { continue }
            let replied = turn.items.contains { item in
                switch item.content {
                case let .agentMessage(message): !message.text.isEmpty
                case .userMessage, .hookPrompt: false
                default: true
                }
            }
            return replied ? .replied : .deliveredWithoutReply
        }
        return .notDelivered
    }

    static func transcript(_ entries: [TranscriptEntry], since date: Date, fingerprint: String) -> SwitchDeliveryVerdict {
        var matched = false
        for entry in entries {
            if case let .user(text, _) = entry.content {
                if matched { return .deliveredWithoutReply }
                if isRecent(entry.createdAt, since: date), Self.fingerprint(text) == fingerprint { matched = true }
                continue
            }
            guard matched else { continue }
            switch entry.content {
            case let .assistant(text, _), let .reasoning(text, _):
                if !text.isEmpty { return .replied }
            case .activity, .plan:
                return .replied
            default:
                continue
            }
        }
        return matched ? .deliveredWithoutReply : .notDelivered
    }

    static func isRecent(_ date: Date, since start: Date) -> Bool {
        date != TranscriptEntry.unrecordedTime && date >= start.addingTimeInterval(-clockSlack)
    }

    static func requestCount(_ entries: [TranscriptEntry]) -> Int {
        entries.reduce(0) { count, entry in
            if case .user = entry.content { return count + 1 }
            return count
        }
    }
}
