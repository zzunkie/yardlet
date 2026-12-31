import SwiftUI

struct SidebarTabKeeping: ViewModifier {
    let section: ShellSection
    let mail: MailWindowState
    let calendar: CalendarWindowState
    let mailbox: MailboxCenter
    let hide: (ShellSection) -> Void
    private let switches = SidebarTabSwitches()
    @AppStorage(SidebarTabMemory.key) private var stored: Data?
    @State private var isRestored = false
    @State private var waitingFolder: SidebarTabMemory.MailFolder?

    private var memory: SidebarTabMemory { SidebarTabMemory(stored) }

    func body(content: Content) -> some View {
        content
            .onAppear(perform: restore)
            .onChange(of: section) { _, section in switches.noteOpened(SidebarTab(section)) }
            .onChange(of: mail.selection) { _, thread in
                guard let thread else { return }
                remember { $0.mailThread = thread }
            }
            .onChange(of: mail.mailbox) { _, mailbox in
                waitingFolder = nil
                remember { $0.remember(mailbox) }
            }
            .onChange(of: calendar.span) { _, span in remember { $0.calendarSpan = span.rawValue } }
            .onChange(of: switches.shown) { _, shown in
                if !shown.contains(SidebarTab(section)) { hide(section) }
            }
            .task(id: MailArrival(accounts: mailbox.accounts.map(\.id), listed: Set(mailbox.folders.keys))) {
                openWaitingFolder()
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
        if !switches.isShown(SidebarTab(section)) { hide(section) }
        openWaitingFolder()
    }

    private func openWaitingFolder() {
        guard mailbox.isEnabled, !mailbox.accounts.isEmpty, let folder = waitingFolder else { return }
        if mailbox.account(folder.accountID) == nil {
            waitingFolder = nil
        } else if mailbox.folders[folder.accountID] != nil {
            waitingFolder = nil
            if mailbox.folder(folder.selection) != nil { mail.show(folder.selection, in: mailbox) }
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
                          mailbox: MailboxCenter, hide: @escaping (ShellSection) -> Void) -> some View {
        if NewDesign.isOn {
            modifier(SidebarTabKeeping(section: section, mail: mail, calendar: calendar, mailbox: mailbox, hide: hide))
        } else {
            self
        }
    }
}
