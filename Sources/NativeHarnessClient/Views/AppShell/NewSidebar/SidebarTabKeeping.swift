import SwiftUI

struct SidebarTabKeeping: ViewModifier {
    let section: ShellSection
    let mail: MailWindowState
    let calendar: CalendarWindowState
    let mailbox: MailboxCenter
    let select: (ShellSection) -> Void
    private let switches = SidebarTabSwitches()
    @AppStorage(SidebarTabMemory.key) private var stored: Data?
    @State private var isRestored = false
    @State private var waiting: SidebarTabMemory?

    private var memory: SidebarTabMemory { SidebarTabMemory(stored) }

    func body(content: Content) -> some View {
        content
            .onAppear(perform: restore)
            .onChange(of: section) { _, section in
                let tab = SidebarTab(section)
                switches.noteOpened(tab)
                remember { $0.tab = tab }
            }
            .onChange(of: mail.selection) { _, thread in
                guard waiting == nil else { return }
                remember { $0.mailThread = thread }
            }
            .onChange(of: mail.mailbox) { _, mailbox in
                guard waiting == nil else { return }
                remember { $0.remember(mailbox) }
            }
            .onChange(of: calendar.span) { _, span in remember { $0.calendarSpan = span.rawValue } }
            .onChange(of: switches.shown) { _, shown in
                if !shown.contains(SidebarTab(section)) { select(.tasks) }
            }
            .task(id: mailbox.accounts.map(\.id)) { openWaitingMail() }
    }

    private func restore() {
        guard !isRestored else { return }
        isRestored = true
        let memory = memory
        if let span = memory.calendarSpan.flatMap(CalendarSpan.init(rawValue:)), span != calendar.span {
            calendar.show(calendar.anchor, as: span)
        }
        if memory.mailThread != nil || memory.mailFolder != nil { waiting = memory }
        let tab = switches.isShown(memory.tab) ? memory.tab : .tasks
        if tab != SidebarTab(section) { select(tab.section) }
        openWaitingMail()
    }

    private func openWaitingMail() {
        guard let waiting, mailbox.isEnabled, !mailbox.accounts.isEmpty else { return }
        self.waiting = nil
        if let folder = waiting.mailFolder, mailbox.account(folder.accountID) != nil {
            mail.show(waiting.mailbox, in: mailbox)
        }
        if let thread = waiting.mailThread, mailbox.account(thread.accountID) != nil {
            mail.select(thread, in: mailbox)
        }
    }

    private func remember(_ change: (inout SidebarTabMemory) -> Void) {
        guard isRestored else { return }
        var memory = memory
        change(&memory)
        guard let data = memory.data, data != stored else { return }
        stored = data
    }
}

extension View {
    @ViewBuilder
    func keepsSidebarTabs(section: ShellSection, mail: MailWindowState, calendar: CalendarWindowState,
                          mailbox: MailboxCenter, select: @escaping (ShellSection) -> Void) -> some View {
        if NewDesign.isOn {
            modifier(SidebarTabKeeping(section: section, mail: mail, calendar: calendar, mailbox: mailbox, select: select))
        } else {
            self
        }
    }
}
