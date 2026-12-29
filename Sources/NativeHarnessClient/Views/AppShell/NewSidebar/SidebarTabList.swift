import SwiftUI

struct SidebarTabList: View {
    let tab: SidebarTab
    let mailbox: MailboxCenter
    @Bindable var mailWindow: MailWindowState
    let calendar: CalendarCenter
    let calendarWindow: CalendarWindowState
    let schedules: [ScheduledTask]
    let isConnected: Bool
    let googleAccountsMissingFromMail: [String]
    let onAddGoogleAccountsToMail: () -> Void
    let onNewMessage: () -> Void
    let onSelectEvent: (CalendarEvent) -> Void
    let onOpenConnectors: () -> Void
    let notes: NoteBook
    let onOpenNote: (String) -> Void
    let onNewNote: () -> Void
    let accountMenu: SidebarAccountMenuContext
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(spacing: 0) {
            list.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            DesignRule()
            SidebarFooter(context: accountMenu)
                .padding(.horizontal, 4)
                .padding(.vertical, 5)
                .accessibilitySortPriority(ParityAccessibility.secondary)
        }
        .background(ParityTheme.sidebar)
        .focusSection()
    }

    @ViewBuilder
    private var list: some View {
        switch tab {
        case .mail where isConnected:
            MailListRail(center: mailbox, window: mailWindow, onNewMessage: onNewMessage,
                         onRefresh: { Task { await mailbox.refresh() } },
                         googleAccountsMissingFromMail: googleAccountsMissingFromMail,
                         onAddGoogleAccountsToMail: onAddGoogleAccountsToMail)
        case .calendar where isConnected:
            CalendarListRail(center: calendar, window: calendarWindow, schedules: schedules,
                             onSelectEvent: onSelectEvent, onOpenConnectors: onOpenConnectors)
        case .notes:
            NotesSidebarList(book: notes, onOpen: onOpenNote, onCreate: onNewNote)
        default:
            Text(L10n.string(tab == .mail ? "No mail connected" : "No calendar connected"))
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SidebarMetrics.rowInset + 9)
                .padding(.top, ParitySpace.s8)
        }
    }
}
