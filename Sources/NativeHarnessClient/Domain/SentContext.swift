import Foundation

enum SentContext {
    static let sources: Set<String> = [
        BotCallText.contextSource, FileRewindCenter.contextSource, HarnessSwitchContext.source, HarnessSwitchContext.deltaSource
    ]

    static func split(_ text: String) -> (context: String, words: String)? {
        var words = text
        var parts: [String] = []
        while let parsed = YardletContextEnvelope.parse(words), sources.contains(parsed.envelope.source) {
            parts.append(parsed.envelope.text)
            words = parsed.message
        }
        return parts.isEmpty ? nil : (parts.joined(separator: "\n\n"), words)
    }

    static func words(in text: String) -> String {
        split(text)?.words ?? text
    }
}

extension CodexComposerDraft {
    var takingOffSentContext: (draft: CodexComposerDraft, context: String?) {
        var kept: [CodexUserInput] = []
        var contexts: [String] = []
        for input in inputs {
            guard case let .text(value, _) = input, let sent = SentContext.split(value) else {
                kept.append(input)
                continue
            }
            contexts.append(sent.context)
            if !sent.words.isEmpty { kept.append(.text(sent.words)) }
        }
        return (CodexComposerDraft(inputs: kept), contexts.isEmpty ? nil : contexts.joined(separator: "\n\n"))
    }

    func sending(context: String?) -> CodexComposerDraft {
        guard let context, !context.isEmpty else { return self }
        return CodexComposerDraft(inputs: [.text(context)] + inputs)
    }
}
