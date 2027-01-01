import Foundation
import Observation

enum WindowMailPlace {
    static func opens(_ thread: MailThreadKey?, insteadOf chosen: MailThreadKey?, hasAccount: (UUID) -> Bool) -> Bool {
        guard thread != chosen else { return false }
        return thread.map { hasAccount($0.accountID) } ?? true
    }

    static func item(for thread: MailThreadKey?, shown: WindowItem, moved: MailMove?) -> WindowItem? {
        guard case let .mail(current) = shown, let thread, thread != current,
              moved.map({ $0.from != current || $0.to != thread }) ?? true else { return nil }
        return .mail(thread)
    }

    static func staysOpen(from old: WindowItem?, to new: WindowItem) -> Bool {
        old?.section == .mail && new.section == .mail
    }
}

struct WindowPlacesOffered: Equatable {
    var mail: Bool
    var calendar: Bool
    var notes = false

    static func shown(in defaults: UserDefaults) -> Self {
        Self(mail: SidebarTabVisibility.isShown(.mail, in: defaults),
             calendar: SidebarTabVisibility.isShown(.calendar, in: defaults),
             notes: SidebarTabVisibility.isShown(.notes, in: defaults))
    }

    func keeps(_ item: WindowItem) -> Bool {
        switch item {
        case .mail: mail
        case .calendar: calendar
        case .notes: notes
        case .bot: false
        case .home, .session, .split, .personalAgent, .remoteTask: true
        }
    }
}

@MainActor
final class WindowMailSync {
    private let splits: SplitStore
    private let windows: SplitWindows
    private let mailbox: MailboxCenter
    private let onFollow: @MainActor () -> Void
    private var mail: MailWindowState?
    private var chosen: MailThreadKey?
    private var moved: UUID?
    private var accounts: Set<UUID> = []
    private var reads = 0
    private var isEnded = false

    init(_ splits: SplitStore, in windows: SplitWindows, mailbox: MailboxCenter, onFollow: @escaping @MainActor () -> Void) {
        self.splits = splits
        self.windows = windows
        self.mailbox = mailbox
        self.onFollow = onFollow
    }

    func start() { follow() }

    func use(_ mail: MailWindowState) {
        self.mail = mail
        chosen = mail.selection
        moved = mail.moved?.id
        follow()
    }

    func end() { isEnded = true }

    func show() {
        guard let mail, case let .mail(thread) = splits.selection,
              WindowMailPlace.opens(thread, insteadOf: mail.selection, hasAccount: { mailbox.account($0) != nil }) else { return }
        mail.picks.clear()
        mail.select(thread, in: mailbox)
        chosen = mail.selection
    }

    private func follow() {
        guard !isEnded else { return }
        reads += 1
        let read = reads
        let (thread, move, known) = withObservationTracking {
            (mail?.selection, mail?.moved, Set(mailbox.accounts.map(\.id)))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == read else { return }
                self.follow()
            }
        }
        take(move)
        take(thread)
        take(known)
    }

    private func take(_ move: MailMove?) {
        guard let move, move.id != moved else { return }
        moved = move.id
        windows.replace(.mail(move.from), with: .mail(move.to))
        onFollow()
    }

    private func take(_ thread: MailThreadKey?) {
        guard thread != chosen else { return }
        chosen = thread
        guard let item = WindowMailPlace.item(for: thread, shown: splits.selection, moved: mail?.moved) else { return }
        splits.activate(item)
        onFollow()
    }

    private func take(_ known: Set<UUID>) {
        guard known != accounts else { return }
        let gone = accounts.subtracting(known)
        accounts = known
        if !gone.isEmpty {
            splits.forgetMail(of: gone)
            onFollow()
        }
        show()
    }
}
