import Foundation

extension SidebarTabMemory {
    enum FolderStep: Equatable, Sendable {
        case waits
        case forgets
        case opens
    }

    var restoredSpan: CalendarSpan? { calendarSpan.flatMap(CalendarSpan.init(rawValue:)) }
}

extension SidebarTabMemory.MailFolder {
    @MainActor
    func step(in mailbox: MailboxCenter) -> SidebarTabMemory.FolderStep {
        guard mailbox.isEnabled, !mailbox.accounts.isEmpty else { return .waits }
        guard mailbox.account(accountID) != nil else { return .forgets }
        guard mailbox.folders[accountID] != nil else { return .waits }
        return mailbox.folder(selection) == nil ? .forgets : .opens
    }
}
