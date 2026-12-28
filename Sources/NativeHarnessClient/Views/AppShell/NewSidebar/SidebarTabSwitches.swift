import SwiftUI

struct SidebarTabSwitches: DynamicProperty {
    @AppStorage(MailboxPreference.key) private var mail: Bool?
    @AppStorage(CalendarPreference.key) private var calendar: Bool?
    @AppStorage(SidebarTabVisibility.notesKey) private var notes: Bool?
    @AppStorage(SidebarTabReading.mailOpenedKey) private var mailOpened = false
    @AppStorage(SidebarTabReading.calendarOpenedKey) private var calendarOpened = false

    var shown: [SidebarTab] { SidebarTab.allCases.filter(isShown) }

    var showsStrip: Bool { SidebarTabVisibility.showsStrip(shown) }

    func isShown(_ tab: SidebarTab) -> Bool {
        switch tab {
        case .tasks: true
        case .mail: mail ?? true
        case .calendar: calendar ?? true
        case .notes: notes ?? true
        }
    }

    func setShown(_ tab: SidebarTab, _ isShown: Bool) {
        guard self.isShown(tab) != isShown else { return }
        let stored: Bool? = isShown ? nil : false
        switch tab {
        case .tasks: break
        case .mail: mail = stored
        case .calendar: calendar = stored
        case .notes: notes = stored
        }
    }

    func noteOpened(_ tab: SidebarTab) {
        guard isShown(tab) else { return }
        switch tab {
        case .mail: if !mailOpened { mailOpened = true }
        case .calendar: if !calendarOpened { calendarOpened = true }
        case .tasks, .notes: break
        }
    }
}
