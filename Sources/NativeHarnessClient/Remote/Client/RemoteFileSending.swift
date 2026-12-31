import Foundation

@MainActor
final class RemoteFileSending {
    private(set) var press = RemoteMessagePress(at: .now)
    private let draft: TaskComposerDraft
    private let messageID: String
    private let isSeen: @MainActor () -> Bool
    private let isAsChosen: @MainActor () -> Bool

    init(draft: TaskComposerDraft, messageID: String, isAsChosen: @escaping @MainActor () -> Bool = { true },
         isSeen: @escaping @MainActor () -> Bool) {
        self.draft = draft
        self.messageID = messageID
        self.isAsChosen = isAsChosen
        self.isSeen = isSeen
    }

    var isUnchanged: Bool { draft.awaitsAnswer(to: messageID) && isAsChosen() }

    var goesOnAfterLoss: Bool { isUnchanged && isSeen() }

    func begin() { draft.dropAttachmentNotice() }

    func arrived() { press = RemoteMessagePress(at: .now) }

    func tellNothingSent(by model: RemoteHostModel) {
        guard isUnchanged else {
            guard !draft.isMessageEmpty else { return }
            return draft.refuseAttachment(L10n.string(
                "What you wrote, attached or chose changed while the files were being sent, so nothing was sent. Send it when it is ready."))
        }
        guard model.commandError == RemoteHostModel.message(for: RemoteHostModel.notConnected, host: model.name) else { return }
        model.commandError = nil
        draft.refuseAttachment(L10n.format(
            "The connection to %@ was lost before the files had arrived, so nothing was sent. Send it again.", model.name))
    }

    func tellUnanswered(by model: RemoteHostModel) -> Bool {
        guard model.offersMessageIDs, isAsChosen(), draft.holdsOnly(messageID),
              model.commandError == RemoteHostModel.message(for: RemoteHostModel.notConnected, host: model.name) else { return false }
        model.commandError = nil
        draft.refuseAttachment(L10n.format(
            "%@ hasn't answered, so this message may not have been sent. Send it again unchanged: it won't be sent twice.",
            model.name))
        return true
    }
}
