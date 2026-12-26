import Foundation
import UWP
import WinUI

@MainActor
final class TaskErrorCard {
    struct Reading: Equatable {
        let taskID: SessionRecord.ID
        let harness: HarnessKind
        let message: String
        var otherAccount: String?
        var switchError: String?
        var isArchived = false
    }

    let view = Border()
    var showHarnessSettings: @MainActor () -> Void = {}
    var onLoseKeyboard: @MainActor () -> Void = {}
    private let signIn: HarnessSignIn
    private let log: QAEventLog
    private let surface: PrivateFeedbackContext.Surface
    private var shown: Reading?
    private var notices: TaskProviderNotices?
    private var signInRow: SignInRow?
    private var hasKeyboard = false

    init(signIn: HarnessSignIn, log: QAEventLog, surface: PrivateFeedbackContext.Surface) {
        self.signIn = signIn
        self.log = log
        self.surface = surface
        view.visibility = .collapsed
        WindowsTheme.conversationColumn(view, top: 8)
        view.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        view.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
    }

    func show(_ reading: Reading?, notices: TaskProviderNotices? = nil) {
        self.notices = notices
        guard reading != shown else { return }
        let hadKeyboard = hasKeyboard
        if shown?.message != reading?.message { log.write("task error: \(reading == nil ? "gone" : "shown")") }
        shown = reading
        signInRow = reading.flatMap(signInRow)
        view.child = reading.map(card)
        view.visibility = reading == nil ? .collapsed : .visible
        if hadKeyboard { onLoseKeyboard() }
    }

    private func signInRow(for reading: Reading) -> SignInRow? {
        guard SignInRow.isOffered(for: reading.message, harness: reading.harness) else { return nil }
        let row = SignInRow(signIn: signIn, taskID: reading.taskID)
        row.show(reading.harness)
        return row
    }

    private func card(_ reading: Reading) -> UIElement {
        let continueElsewhere: @MainActor () -> Void = { [weak self] in
            self?.notices?.paymentRecovery(for: reading.message, harness: reading.harness)?.resume()
        }
        let unarchive: @MainActor () async -> Void = { [weak self] in await self?.notices?.unarchive?() }
        return ConversationMessages.errorCard(
            ConversationTurnError(title: nil, message: reading.message, isRecoverable: true), harness: reading.harness,
            retry: nil, showHarnessSettings: { [weak self] in self?.showHarnessSettings() }, signIn: signInRow,
            continueElsewhere: reading.otherAccount == nil ? nil : continueElsewhere, otherAccount: reading.otherAccount,
            switchError: reading.switchError, unarchive: reading.isArchived ? unarchive : nil, surface: surface)
    }
}

extension TaskErrorCard.Reading {
    @MainActor
    init?(of session: SessionRecord, in model: AppModel, notices: TaskProviderNotices?) {
        guard let message = model.errorNotice(for: session) else { return nil }
        self.init(taskID: session.id, harness: session.harness, message: message,
                  otherAccount: notices?.paymentRecovery(for: message, harness: session.harness)?.name,
                  switchError: ProviderSignIn.needsSubscriptionPayment(message, harness: session.harness)
                      ? notices?.switchError : nil,
                  isArchived: notices?.unarchive != nil && CodexThreadArchived.explains(message))
    }
}

struct PaymentRefusal: Equatable {
    let message: String
    let otherAccount: String?

    @MainActor
    init?(_ messages: [String?], harness: HarnessKind, notices: TaskProviderNotices?) {
        guard let notices, notices.canContinue, let message = messages.compactMap(\.self).first(where: {
            ProviderSignIn.needsSubscriptionPayment($0, harness: harness)
        }) else { return nil }
        self.message = message
        otherAccount = notices.paymentRecovery(for: message, harness: harness)?.name
    }
}
