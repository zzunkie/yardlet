import Foundation
import Observation

struct MailUndoAction: Equatable, Sendable {
    var accountID: UUID
    var change: MailThreadChange
    var threadIDs: [String]
    var messages: [String: [MailMovedMessages]] = [:]
}

struct MailUndoStep: Identifiable, Equatable {
    let id = UUID()
    var change: MailThreadChange
    var count: Int
    var actions: [MailUndoAction]

    var words: String {
        switch change {
        case .archived: L10n.counted(count, "%lld conversation archived", "%lld conversations archived")
        case .trashed: L10n.counted(count, "%lld conversation moved to the Trash", "%lld conversations moved to the Trash")
        case .spam: L10n.counted(count, "%lld conversation reported as spam", "%lld conversations reported as spam")
        case .moved: L10n.counted(count, "%lld conversation moved", "%lld conversations moved")
        case .starred(true): L10n.counted(count, "%lld conversation starred", "%lld conversations starred")
        case .starred(false): L10n.counted(count, "%lld conversation unstarred", "%lld conversations unstarred")
        case .read(true): L10n.counted(count, "%lld conversation marked as read", "%lld conversations marked as read")
        case .read(false): L10n.counted(count, "%lld conversation marked as unread", "%lld conversations marked as unread")
        case .notSpam: L10n.counted(count, "%lld conversation moved to the inbox", "%lld conversations moved to the inbox")
        case .untrash: L10n.counted(count, "%lld conversation moved out of the Trash", "%lld conversations moved out of the Trash")
        }
    }
}

@MainActor @Observable
final class MailUndoStack {
    typealias Timer = @MainActor (Duration, @escaping @MainActor () -> Void) -> (@MainActor () -> Void)

    static let toastTime: Duration = .seconds(5)
    static let longest = 100

    private(set) var toast: MailUndoStep?
    private(set) var steps: [MailUndoStep] = []
    @ObservationIgnored private let timer: Timer
    @ObservationIgnored private var cancelToast: (@MainActor () -> Void)?

    init(timer: @escaping Timer = MailUndoStack.sleeping) {
        self.timer = timer
    }

    var canUndo: Bool { !steps.isEmpty }

    func push(_ step: MailUndoStep) {
        keep(step)
        show(step)
    }

    func putBack(_ step: MailUndoStep) {
        keep(step)
    }

    private func keep(_ step: MailUndoStep) {
        steps.append(step)
        if steps.count > Self.longest { steps.removeFirst(steps.count - Self.longest) }
    }

    func takeLast() -> MailUndoStep? {
        guard let step = steps.popLast() else { return nil }
        if toast?.id == step.id { dismissToast() }
        return step
    }

    func dismissToast() {
        cancelToast?()
        cancelToast = nil
        if toast != nil { toast = nil }
    }

    func forgetAccounts(keeping kept: Set<UUID>) {
        let remaining = steps.compactMap { step -> MailUndoStep? in
            var step = step
            let before = step.actions.count
            step.actions.removeAll { !kept.contains($0.accountID) }
            if step.actions.count != before { step.count = step.actions.reduce(0) { $0 + $1.threadIDs.count } }
            return step.actions.isEmpty ? nil : step
        }
        guard remaining != steps else { return }
        steps = remaining
        guard let toast else { return }
        if let shown = steps.first(where: { $0.id == toast.id }) {
            if shown != toast { self.toast = shown }
        } else {
            dismissToast()
        }
    }

    private func show(_ step: MailUndoStep) {
        cancelToast?()
        toast = step
        let id = step.id
        cancelToast = timer(Self.toastTime) { [weak self] in
            guard let self, self.toast?.id == id else { return }
            self.toast = nil
            self.cancelToast = nil
        }
    }

    static func sleeping(_ duration: Duration, _ fire: @escaping @MainActor () -> Void) -> (@MainActor () -> Void) {
        let task = Task { @MainActor in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            fire()
        }
        return { task.cancel() }
    }
}
