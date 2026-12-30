import Foundation
import YardletRemote

enum BotDraftApprovalCard {
    static func request(_ draft: BotDraft, offerSendByWord: Bool) -> PermissionRequest {
        var actions = [
            PermissionRequestAction(id: BotDraftCardAction.send.rawValue, text: LocalizedText("Send"), decision: .allow,
                                    kind: BotDraftCardAction.send.rawValue),
            PermissionRequestAction(id: BotDraftCardAction.dontSend.rawValue, text: LocalizedText("Don't send"),
                                    decision: .deny, kind: BotDraftCardAction.dontSend.rawValue)
        ]
        if offerSendByWord, !draft.tainted {
            actions.append(PermissionRequestAction(id: BotDraftCardAction.sendByWord.rawValue,
                                                   text: LocalizedText("Send by word from now on"), decision: .allow,
                                                   kind: BotDraftCardAction.sendByWord.rawValue))
        }
        return PermissionRequest(id: "bot-draft-" + draft.id, title: title(draft.content.kind), detail: detail(draft),
                                 command: nil, actions: actions, requiresInAppAnswer: true)
    }

    static func detail(_ draft: BotDraft) -> String {
        let content = draft.content
        func people(_ list: [String]) -> String? { list.isEmpty ? nil : list.joined(separator: ", ") }
        let preview = MailDraftPreview(
            to: people(content.recipients), cc: people(content.cc), bcc: people(content.bcc),
            subject: content.subject.isEmpty ? nil : content.subject, body: content.body,
            attachments: content.attachments.map {
                GmailAttachmentFiles.File(name: RemoteFileDownload.visible($0.name), size: $0.size,
                                          place: RemoteFileDownload.visible($0.location))
            })
        let lines = riskLines(draft.risk) + [L10n.format("Account: %@", content.channel)] + eventLines(content)
        return lines.joined(separator: "\n") + "\n\n"
            + MailDraftApproval.draftDetail(preview, bodyLimit: nil, listing: content.attachments.count)
    }

    static func eventLines(_ content: BotDraftContent) -> [String] {
        func shown(_ key: String) -> String? {
            guard let text = content.details[key], !text.isEmpty else { return nil }
            let moment = ScheduleToolText.moment(text, calendar: .autoupdatingCurrent)
            return RemoteFileDownload.visible(moment?.formatted(date: .abbreviated, time: .shortened) ?? text)
        }
        var lines: [String] = []
        if let start = shown(BotDraftDetail.start) {
            lines.append(L10n.format("When: %@", shown(BotDraftDetail.end).map { "\(start) – \($0)" } ?? start))
        }
        if let location = content.details[BotDraftDetail.location], !location.isEmpty {
            lines.append(L10n.format("Location: %@", RemoteFileDownload.visible(location)))
        }
        return lines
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
