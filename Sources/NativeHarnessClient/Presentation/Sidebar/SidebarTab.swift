import Foundation

enum SidebarTab: String, CaseIterable, Identifiable, Codable, Sendable {
    case tasks, mail, calendar, notes

#if os(Windows)
    static var offered: [SidebarTab] { allCases.filter { $0 != .notes || NewDesign.shows(.notes) } }
#else
    static let offered = SidebarTab.allCases
#endif

    var id: Self { self }

    init(_ section: ShellSection) {
        switch section {
        case .tasks: self = .tasks
        case .mail: self = .mail
        case .calendar: self = .calendar
        case .notes: self = .notes
        }
    }

    var section: ShellSection {
        switch self {
        case .tasks: .tasks
        case .mail: .mail
        case .calendar: .calendar
        case .notes: .notes
        }
    }

    var title: String {
        switch self {
        case .tasks: L10n.string("Tasks")
        case .mail: L10n.string("Mail")
        case .calendar: L10n.string("Calendar (sidebar)")
        case .notes: L10n.string("Notes")
        }
    }

    var symbol: String {
        switch self {
        case .tasks: "bubble.left"
        case .mail: "envelope"
        case .calendar: "calendar"
        case .notes: "doc.text"
        }
    }

    var selectedSymbol: String { self == .calendar ? symbol : symbol + ".fill" }

    var hideTitle: String { L10n.format("Hide %@ Tab", title) }

    var menuTitle: String { L10n.format("%@ Tab", title) }

    var visibilityKey: String? {
        switch self {
        case .tasks: nil
        case .mail: MailboxPreference.key
        case .calendar: CalendarPreference.key
        case .notes: SidebarTabVisibility.notesKey
        }
    }
}

enum SidebarTabVisibility {
    static let notesKey = "YardletNotesTab"

    static var hideableTabs: [SidebarTab] { SidebarTab.offered.filter { $0.visibilityKey != nil } }

    static func isShown(_ tab: SidebarTab, in defaults: UserDefaults = .yardlet) -> Bool {
        guard SidebarTab.offered.contains(tab) else { return false }
        guard let key = tab.visibilityKey else { return true }
        return defaults.object(forKey: key) as? Bool ?? true
    }

    static func shown(in defaults: UserDefaults = .yardlet) -> [SidebarTab] {
        SidebarTab.offered.filter { isShown($0, in: defaults) }
    }

    static func showsStrip(_ shown: [SidebarTab]) -> Bool { shown.contains { $0 != .tasks } }

    static func hide(_ tab: SidebarTab, in defaults: UserDefaults = .yardlet) {
        guard let key = tab.visibilityKey, isShown(tab, in: defaults) else { return }
        defaults.set(false, forKey: key)
    }

    static func show(_ tab: SidebarTab, in defaults: UserDefaults = .yardlet) {
        guard let key = tab.visibilityKey, !isShown(tab, in: defaults) else { return }
        if let opened = SidebarTabReading.openedKey(tab), defaults.bool(forKey: opened) {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    static func set(_ tab: SidebarTab, isShown: Bool, in defaults: UserDefaults = .yardlet) {
        if isShown { show(tab, in: defaults) } else { hide(tab, in: defaults) }
    }

    static func shownTab(_ tab: SidebarTab, in defaults: UserDefaults = .yardlet) -> SidebarTab {
        isShown(tab, in: defaults) ? tab : .tasks
    }
}
