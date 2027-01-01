import Foundation
import Observation

@MainActor
final class SidebarTabKeeper {
    private struct Seen: Equatable {
        var thread: MailThreadKey?
        var mailbox: MailboxSelection?
        var span: CalendarSpan?
    }

    private let defaults: UserDefaults
    private let mailbox: MailboxCenter
    private var mail: MailWindowState?
    private var calendar: CalendarWindowState?
    private var waiting: SidebarTabMemory.MailFolder?
    private var seen = Seen()
    private var reads = 0
    private var isEnded = false

    init(mailbox: MailboxCenter, defaults: UserDefaults = .yardlet) {
        self.mailbox = mailbox
        self.defaults = defaults
    }

    func use(_ mail: MailWindowState) {
        self.mail = mail
        waiting = SidebarTabMemory.stored(in: defaults).mailFolder
        seen.thread = mail.selection
        seen.mailbox = mail.mailbox
        follow()
    }

    func use(_ calendar: CalendarWindowState) {
        self.calendar = calendar
        if let span = SidebarTabMemory.stored(in: defaults).restoredSpan, span != calendar.span {
            calendar.show(calendar.anchor, as: span)
        }
        seen.span = calendar.span
        follow()
    }

    func leaveFolder() { waiting = nil }

    func end() {
        guard !isEnded else { return }
        take(now)
        isEnded = true
    }

    private var now: Seen { Seen(thread: mail?.selection, mailbox: mail?.mailbox, span: calendar?.span) }

    private func follow() {
        guard !isEnded else { return }
        reads += 1
        let read = reads
        let (now, step) = withObservationTracking {
            (self.now, mail == nil ? nil : waiting?.step(in: mailbox))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == read else { return }
                self.follow()
            }
        }
        take(now)
        open(step)
    }

    private func take(_ now: Seen) {
        guard now != seen else { return }
        let before = seen
        seen = now
        var memory = SidebarTabMemory.stored(in: defaults)
        let kept = memory
        if let thread = now.thread, thread != before.thread { memory.mailThread = thread }
        if let place = now.mailbox, place != before.mailbox {
            waiting = nil
            memory.remember(place)
        }
        if let span = now.span, span != before.span { memory.calendarSpan = span.rawValue }
        if memory != kept, let data = memory.data { defaults.set(data, forKey: SidebarTabMemory.key) }
    }

    private func open(_ step: SidebarTabMemory.FolderStep?) {
        guard let folder = waiting, let step, step != .waits else { return }
        waiting = nil
        if step == .opens { mail?.show(folder.selection, in: mailbox) }
    }
}
