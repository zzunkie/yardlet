import Foundation

enum SidebarTabReading {
    static let mailOpenedKey = "YardletMailboxOpened"
    static let calendarOpenedKey = "YardletCalendarOpened"

    static func openedKey(_ tab: SidebarTab) -> String? {
        switch tab {
        case .mail: mailOpenedKey
        case .calendar: calendarOpenedKey
        case .tasks, .notes: nil
        }
    }

    static func reads(_ tab: SidebarTab, in defaults: UserDefaults = .yardlet) -> Bool {
        guard let openedKey = openedKey(tab), let visibilityKey = tab.visibilityKey,
              SidebarTabVisibility.isShown(tab, in: defaults) else { return false }
        return defaults.bool(forKey: openedKey) || defaults.object(forKey: visibilityKey) as? Bool == true
    }

    static func noteOpened(_ tab: SidebarTab, in defaults: UserDefaults = .yardlet) {
        guard let key = openedKey(tab), SidebarTabVisibility.isShown(tab, in: defaults),
              !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
    }

    static func isOn(_ tab: SidebarTab, legacyKey: String, in defaults: UserDefaults,
                     newDesign: Bool = NewDesign.shows(.sidebarTabs)) -> Bool {
        newDesign ? reads(tab, in: defaults) : defaults.object(forKey: legacyKey) as? Bool ?? false
    }
}
