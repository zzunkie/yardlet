import Foundation
import Observation

struct MailUndoAction: Equatable, Sendable {
    var accountID: UUID
    var change: MailThreadChange
    var threadIDs: [String]
    var messages: [String: [MailMovedMessages]] = [:]

    mutating func rename(_ threads: [MailThreadKey: MailThreadKey], messages renamed: [MailThreadKey: [String: String]]) {
        func key(_ id: String) -> MailThreadKey { MailThreadKey(accountID: accountID, threadID: id) }
        let moved = messages.count < renamed.count
            ? messages.keys.filter { renamed[key($0)] != nil }
            : renamed.keys.filter { $0.accountID == accountID && messages[$0.threadID] != nil }.map(\.threadID)
        for id in moved {
            guard let now = renamed[key(id)], var groups = messages[id] else { continue }
            for index in groups.indices { groups[index].ids = groups[index].ids.map { now[$0] ?? $0 } }
            messages[id] = groups
        }
        guard !threads.isEmpty else { return }
        for index in threadIDs.indices {
            let id = threadIDs[index]
            guard let now = threads[key(id)], now.threadID != id else { continue }
            threadIDs[index] = now.threadID
            if let groups = messages.removeValue(forKey: id) { messages[now.threadID] = groups }
        }
    }
}

struct MailUndoStep: Identifiable, Equatable {
    let id = UUID()
    var change: MailThreadChange
    var count: Int
    var actions: [MailUndoAction]
    var subject: String? = nil

    static let longestSubject = 40

    var isTold: Bool { change.movesThread || count > 1 }

    var words: String {
        if count == 1, let subject, let words = Self.words(change, of: Self.shortened(subject)) { return words }
        return switch change {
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

    private static func shortened(_ subject: String) -> String {
        let subject = MailText.subject(subject)
        guard subject.count > longestSubject else { return subject }
        return subject.prefix(longestSubject).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func words(_ change: MailThreadChange, of subject: String) -> String? {
        switch change {
        case .archived: L10n.format("“%@” archived", subject)
        case .trashed: L10n.format("“%@” moved to the Trash", subject)
        case .spam: L10n.format("“%@” reported as spam", subject)
        case .moved: L10n.format("“%@” moved", subject)
        case .notSpam: L10n.format("“%@” moved to the inbox", subject)
        case .untrash: L10n.format("“%@” moved out of the Trash", subject)
        case .starred, .read: nil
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
    @ObservationIgnored private var changing = 0
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    init(timer: @escaping Timer = MailUndoStack.sleeping) {
        self.timer = timer
    }

    var canUndo: Bool { !steps.isEmpty }
    var hasSomethingToUndo: Bool { canUndo || changing > 0 }

    func begin() {
        changing += 1
        dismissToast()
    }

    func end() {
        changing -= 1
        guard changing == 0 else { return }
        let waiting = waiting
        self.waiting = []
        for one in waiting { one.resume() }
    }

    func settled() async {
        guard changing > 0 else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func push(_ step: MailUndoStep) {
        keep(step)
        if step.isTold { show(step) } else { dismissToast() }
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

    func rename(_ threads: [MailThreadKey: MailThreadKey], messages: [MailThreadKey: [String: String]]) {
        guard !threads.isEmpty || !messages.isEmpty else { return }
        let renamed = steps.map { step in
            var step = step
            for index in step.actions.indices { step.actions[index].rename(threads, messages: messages) }
            return step
        }
        if renamed != steps { steps = renamed }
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
