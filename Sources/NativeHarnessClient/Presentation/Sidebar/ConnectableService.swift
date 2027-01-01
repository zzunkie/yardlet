import Foundation

struct ConnectableService: Equatable, Identifiable, Sendable {
    let presetID: String
    let symbol: String
    let name: String
    let detail: String
    var id: String { presetID }

    static func offered(for tab: SidebarTab) -> [ConnectableService] {
        switch tab {
        case .mail:
            [ConnectableService(presetID: "gmail", symbol: "envelope", name: "Gmail",
                                detail: L10n.string("Signs in with your Google account.")),
             ConnectableService(presetID: "outlook-mail", symbol: "envelope", name: "Outlook",
                                detail: L10n.string("Signs in with your Microsoft account.")),
             ConnectableService(presetID: "imap-mail", symbol: "at", name: L10n.string("Other mail"),
                                detail: L10n.string("Connects Naver, Daum, iCloud and others with an app password."))]
        case .calendar:
            [ConnectableService(presetID: "google-calendar", symbol: "calendar", name: "Google Calendar",
                                detail: L10n.string("Signs in with your Google account.")),
             ConnectableService(presetID: "outlook-calendar", symbol: "calendar", name: "Outlook Calendar",
                                detail: L10n.string("Signs in with your Microsoft account."))] + ownCalendar
        case .tasks, .notes:
            []
        }
    }

    private static var ownCalendar: [ConnectableService] {
#if os(macOS)
        [ConnectableService(presetID: "apple-calendar", symbol: "calendar", name: L10n.string("Apple Calendar"),
                            detail: L10n.string("Lets Yardlet read the calendars on this Mac."))]
#else
        []
#endif
    }
}

extension SidebarTab {
    var connectHeading: String {
        L10n.string(self == .mail ? "Connect your mail" : "Connect your calendar")
    }

    var connectExplanation: String {
        L10n.string(self == .mail
            ? "Read and answer mail here, and ask an AI to draft a reply."
            : "See your events here. Your next event shows at the top of Home.")
    }
}
