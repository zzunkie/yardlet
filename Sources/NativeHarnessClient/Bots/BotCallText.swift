import Foundation

struct BotCallLine: Equatable, Sendable {
    var speaker: String
    var text: String
}

enum BotCallText {
    static let contextSource = "calls"
    static let contextCharacters = 6_000
    static let lineCharacters = 1_200

    static func request(_ call: BotCall, from caller: String, context: [BotCallLine]) -> String {
        let alone = call.callees(in: 1).count > 1 ? "" : "Only you were woken; "
        var parts = ["\(caller) called you by name in the conversation \"\(clean(call.conversation.name))\". "
            + alone + "your reply is shown there under your name."]
        let excerpt = transcript(context)
        if !excerpt.isEmpty { parts.append("The conversation so far, oldest first:\n" + excerpt) }
        parts.append("What \(caller) said to you:\n" + call.text)
        return parts.joined(separator: "\n\n")
    }

    static func withoutCalls(_ text: String) -> String {
        guard let parsed = YardletContextEnvelope.parse(text),
              [contextSource, FileRewindCenter.contextSource].contains(parsed.envelope.source) else { return text }
        return parsed.message
    }

    static func section(for calls: [BotCall]) -> YardletContextEnvelope.Section? {
        let body = calls.map(summary).filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !body.isEmpty else { return nil }
        return YardletContextEnvelope.Section(
            id: contextSource, title: "Others the person called here since your last turn", body: body)
    }

    static func summary(_ call: BotCall) -> String {
        var lines = ["The person said: " + oneLine(call.text)]
        for callee in call.callees {
            switch callee.status {
            case .answered where callee.isQuiet:
                continue
            case .answered:
                let verb = callee.round > 1 ? " added after reading the others: " : " replied: "
                lines.append(clean(callee.party.name) + verb + oneLine(callee.reply ?? ""))
            case .failed:
                lines.append("\(clean(callee.party.name)) could not reply.")
            case .waiting, .held, .stopped:
                continue
            }
        }
        return lines.joined(separator: "\n")
    }

    static func transcript(_ lines: [BotCallLine]) -> String {
        var kept: [String] = []
        var total = 0
        for line in lines.reversed() {
            let text = "\(clean(line.speaker)): " + oneLine(line.text)
            guard total + text.count <= contextCharacters else { break }
            kept.append(text)
            total += text.count + 1
        }
        return kept.reversed().joined(separator: "\n")
    }

    static func oneLine(_ text: String) -> String {
        let flat = CredentialText.scrub(text).split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.count > lineCharacters ? String(flat.prefix(lineCharacters)) + "…" : flat
    }

    static func clean(_ name: String) -> String {
        TaskMessage.cleanName(name)
    }
}
