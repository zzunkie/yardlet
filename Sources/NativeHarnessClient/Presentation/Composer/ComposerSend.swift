import Foundation

enum ComposerSend: Equatable {
    case codexDraft(CodexComposerDraft, CodexComposerAction)
    case input(HarnessUserInput, CodexComposerAction)

    func attaching(_ envelope: YardletContextEnvelope) -> ComposerSend {
        guard !envelope.isEmpty else { return self }
        switch self {
        case let .codexDraft(draft, action):
            return .codexDraft(CodexComposerDraft(inputs: [.text(envelope.text)] + draft.inputs), action)
        case let .input(input, action):
            var input = input
            input.text = envelope.attached(to: input.text)
            return .input(input, action)
        }
    }
}

enum UnsentMessagePlace {
    case conversation
    case composer
    case queue
    case sender

    var isPersons: Bool { self == .composer || self == .queue }
}

extension TaskComposerDraft {
    func takeMessage(options: ComposerSessionOptions, action: CodexComposerAction, submitsCodexDraft: Bool,
                     submitsFollowUp: Bool) -> ComposerSend? {
        let draft = submission
        guard !draft.isEmpty else { return nil }
        if options.submission == .codexDraft, submitsCodexDraft {
            blockedAction = nil
            if editState == nil && !options.draftRetention.keepsDraft(afterSending: draft.text) { clear() }
            return .codexDraft(draft, action)
        }
        if action != .automatic {
            guard options.followUp?.delivery == .providerInput, submitsFollowUp else { return nil }
        }
        switch options.input.submission(for: draft) {
        case let .refuse(why):
            notice = why
            return nil
        case let .send(input):
            let keeps = action == .automatic && options.draftRetention.keepsDraft(afterSending: input.text)
            blockedAction = nil
            if editState == nil && !keeps { clear() }
            return .input(input, action)
        }
    }
}

extension ComposerQueueChip {
    static func title(of draft: CodexComposerDraft) -> String {
        if let message = TaskMessage.parse(draft.text) {
            return L10n.format("%@: %@", message.senderLabel, message.body)
        }
        if let notice = YardletSystemNotice.parse(draft.text) { return notice.label }
        if let sent = DiffCommentPrompt.parse(draft.text) {
            guard sent.request.isEmpty else { return sent.request }
            return sent.comments.isEmpty ? BrowserComment.countTitle(sent.browserComments.count)
                : DiffComment.countTitle(sent.comments.count)
        }
        return draft.text.isEmpty ? L10n.string("Attached context") : draft.text
    }
}
