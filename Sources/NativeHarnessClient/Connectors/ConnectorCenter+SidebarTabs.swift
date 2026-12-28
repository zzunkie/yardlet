import Foundation

extension ConnectorCenter {
    func hasAccount(for tab: SidebarTab) -> Bool {
        let services = SidebarTabServices.services(for: tab)
        return connectors.contains { record in record.localService.map(services.contains) ?? false }
    }
}

enum SidebarTabServices {
    static func services(for tab: SidebarTab) -> Set<LocalConnectorService> {
        switch tab {
        case .mail: [.gmail, .outlookMail, .imapMail]
        case .calendar: [.googleCalendar, .outlookCalendar, .appleCalendar]
        case .tasks, .notes: []
        }
    }
}
