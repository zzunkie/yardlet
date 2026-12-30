import SwiftUI

struct SidebarTabKeeping: ViewModifier {
    let section: ShellSection
    let mail: MailWindowState
    let calendar: CalendarWindowState
    let mailbox: MailboxCenter
    let select: (ShellSection) -> Void
    var restored: () -> Void = {}
    var adopt: (MailThreadKey) -> Void = { _ in }
    private let switches = SidebarTabSwitches()
    @AppStorage(SidebarTabMemory.key) private var stored: Data?
    @State private var isRestored = false
    @State private var waitingFolder: SidebarTabMemory.MailFolder?
    @State private var waitingThread: MailThreadKey?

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
                guard waitingThread == nil else { return }
                remember { $0.mailThread = thread }
            }
            .onChange(of: mail.mailbox) { _, mailbox in
                waitingFolder = nil
                remember { $0.remember(mailbox) }
            }
            .onChange(of: calendar.span) { _, span in remember { $0.calendarSpan = span.rawValue } }
            .onChange(of: switches.shown) { _, shown in
                if !shown.contains(SidebarTab(section)) { select(.tasks) }
            }
            .task(id: MailArrival(accounts: mailbox.accounts.map(\.id), listed: Set(mailbox.folders.keys))) {
                openWaitingMail()
            }
    }

    private func restore() {
        guard !isRestored else { return }
        isRestored = true
        let memory = memory
        if let span = memory.calendarSpan.flatMap(CalendarSpan.init(rawValue:)), span != calendar.span {
            calendar.show(calendar.anchor, as: span)
        }
        waitingFolder = memory.mailFolder
        waitingThread = memory.mailThread
        let tab = switches.isShown(memory.tab) ? memory.tab : .tasks
        if tab != SidebarTab(section) { select(tab.section) }
        openWaitingMail()
        restored()
    }

    private func openWaitingMail() {
        guard mailbox.isEnabled, !mailbox.accounts.isEmpty else { return }
        if let folder = waitingFolder {
            if mailbox.account(folder.accountID) == nil {
                waitingFolder = nil
            } else if mailbox.folders[folder.accountID] != nil {
                waitingFolder = nil
                if mailbox.folder(folder.selection) != nil { mail.show(folder.selection, in: mailbox) }
            }
        }
        if let thread = waitingThread {
            waitingThread = nil
            guard mailbox.account(thread.accountID) != nil, mail.selection == nil else { return }
            if section == .mail { adopt(thread) }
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

private struct MailArrival: Hashable {
    let accounts: [UUID]
    let listed: Set<UUID>
}

extension View {
    @ViewBuilder
    func keepsSidebarTabs(section: ShellSection, mail: MailWindowState, calendar: CalendarWindowState,
                          mailbox: MailboxCenter, select: @escaping (ShellSection) -> Void,
                          restored: @escaping () -> Void = {},
                          adopt: @escaping (MailThreadKey) -> Void = { _ in }) -> some View {
        if NewDesign.isOn {
            modifier(SidebarTabKeeping(section: section, mail: mail, calendar: calendar, mailbox: mailbox, select: select,
                                       restored: restored, adopt: adopt))
        } else {
            self
        }
    }
}
