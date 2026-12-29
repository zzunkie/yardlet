import Foundation

enum BotDraftApprovalCard {
    enum ActionID {
        static let send = "bot_draft_send"
        static let dontSend = "bot_draft_dont_send"
        static let sendByWord = "bot_draft_send_by_word"
    }

    static func request(_ draft: BotDraft, offerSendByWord: Bool) -> PermissionRequest {
        var actions = [
            PermissionRequestAction(id: ActionID.send, text: LocalizedText("Send"), decision: .allow, kind: ActionID.send),
            PermissionRequestAction(id: ActionID.dontSend, text: LocalizedText("Don't send"), decision: .deny,
                                    kind: ActionID.dontSend)
        ]
        if offerSendByWord, !draft.tainted {
            actions.append(PermissionRequestAction(id: ActionID.sendByWord, text: LocalizedText("Send by word from now on"),
                                                   decision: .allow, kind: ActionID.sendByWord))
        }
        return PermissionRequest(id: "bot-draft-" + draft.id, title: title(draft.content.kind), detail: detail(draft),
                                 command: nil, actions: actions, requiresInAppAnswer: true)
    }

    static func detail(_ draft: BotDraft) -> String {
        let content = draft.content
        let preview = MailDraftPreview(
            to: content.recipients.isEmpty ? nil : content.recipients.joined(separator: ", "),
            subject: content.subject.isEmpty ? nil : content.subject, body: content.body,
            attachments: content.attachments.map { GmailAttachmentFiles.File(name: $0.name, size: $0.size) })
        let lines = riskLines(draft.risk)
        let body = MailDraftApproval.draftDetail(preview)
        return lines.isEmpty ? body : lines.joined(separator: "\n") + "\n\n" + body
    }

    static func riskLines(_ risk: BotDraftRisk) -> [String] {
        var lines: [String] = []
        if risk.fromOutsideContent { lines.append(L10n.string("Written after reading mail, the web or an event")) }
        if !risk.firstTimeRecipients.isEmpty {
            lines.append(L10n.format("First time sending to: %@", risk.firstTimeRecipients.joined(separator: ", ")))
        }
        if risk.recipientCount > 0 { lines.append(L10n.format("Recipients: %lld", Int64(risk.recipientCount))) }
        if risk.attachmentCount > 0 { lines.append(L10n.format("Attachments to send: %lld", Int64(risk.attachmentCount))) }
        return lines
    }

    private static func title(_ kind: BotDraftKind) -> String {
        switch kind {
        case .mail: L10n.string("Send this mail?")
        case .invite: L10n.string("Send this invitation?")
        case .message: L10n.string("Send this message?")
        case .post: L10n.string("Publish this post?")
        }
    }
}
