import Foundation

protocol MacDataStoring: Sendable {
    func access(_ kind: MacDataKind) -> MacDataAccess
    func requestAccess(_ kind: MacDataKind) async throws -> Bool

    func calendars(_ kind: MacDataKind) throws -> [MacCalendarInfo]
    func events(from start: Date, to end: Date, calendarIDs: [String]?) throws -> [MacEvent]
    func event(id: String, occurrence: Date?) throws -> MacEvent?
    func saveEvent(_ change: MacEventChange) throws -> MacEvent
    func deleteEvent(id: String, occurrence: Date?, futureEvents: Bool) throws

    func reminders(_ query: MacReminderQuery) async throws -> [MacReminder]
    func saveReminder(_ change: MacReminderChange) throws -> MacReminder

    func contacts(matching text: String, limit: Int) throws -> [MacContact]
    func contact(id: String) throws -> MacContact?
}

enum MacDataKind: String, Sendable {
    case calendars
    case reminders
    case contacts

    var settingsName: String {
        switch self {
        case .calendars: L10n.string("Calendars")
        case .reminders: L10n.string("Reminders")
        case .contacts: L10n.string("Contacts")
        }
    }
}

enum MacDataAccess: Equatable, Sendable {
    case granted
    case notDetermined
    case denied
    case restricted
    case writeOnly
    case unavailable
}

enum MacDataError: Error, Equatable, LocalizedError {
    case notAllowed(MacDataKind, MacDataAccess)
    case notFound(String)
    case readOnly(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notAllowed(let kind, .unavailable):
            L10n.format("This build of Yardlet can't ask macOS for %@ access.", kind.settingsName)
        case .notAllowed(let kind, .restricted):
            L10n.format("A device policy keeps Yardlet from %@.", kind.settingsName)
        case .notAllowed(let kind, _):
            L10n.format("macOS doesn't let Yardlet use %@. Turn Yardlet on in System Settings → Privacy & Security → %@, then try again.",
                        kind.settingsName, kind.settingsName)
        case .notFound(let id): "Nothing on this Mac has the ID \(id)."
        case .readOnly(let name): "\(name) doesn't take changes."
        case .failed(let message): message
        }
    }
}

struct MacCalendarInfo: Equatable, Sendable {
    var id: String
    var title: String
    var account: String
    var color: String?
    var allowsChanges: Bool
    var isDefault: Bool
}

struct MacEvent: Equatable, Sendable {
    struct Person: Equatable, Sendable {
        var name: String?
        var email: String?
        var status: String?
    }

    var id: String
    var occurrence: Date?
    var calendarID: String
    var calendarTitle: String
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var timeZone: TimeZone?
    var location: String?
    var notes: String?
    var url: URL?
    var isRecurring: Bool
    var attendees: [Person] = []
    var organizer: Person?
    var availability: String?
    var alarmMinutes: [Int] = []
}

struct MacEventChange: Equatable, Sendable {
    var id: String?
    var occurrence: Date?
    var calendarID: String?
    var title: String?
    var start: Date?
    var end: Date?
    var allDay: Bool?
    var timeZone: TimeZone?
    var location: String?
    var notes: String?
    var url: URL?
    var alarmMinutes: [Int]?
    var futureEvents = false
}

struct MacReminder: Equatable, Sendable {
    var id: String
    var listID: String
    var listTitle: String
    var title: String
    var notes: String?
    var due: DateComponents?
    var priority: Int
    var completed: Bool
    var completionDate: Date?
    var url: URL?
}

struct MacReminderQuery: Equatable, Sendable {
    enum Status: String, Sendable {
        case incomplete
        case completed
        case all
    }

    var listIDs: [String]?
    var status: Status = .incomplete
    var from: Date?
    var to: Date?
}

struct MacReminderChange: Equatable, Sendable {
    var id: String?
    var listID: String?
    var title: String?
    var notes: String?
    var due: DateComponents?
    var priority: Int?
    var completed: Bool?
}

struct MacContact: Equatable, Sendable {
    struct Labeled: Equatable, Sendable {
        var label: String?
        var value: String
    }

    var id: String
    var givenName: String
    var familyName: String
    var nickname: String?
    var organization: String?
    var jobTitle: String?
    var emails: [Labeled] = []
    var phones: [Labeled] = []
    var addresses: [Labeled] = []
    var birthday: DateComponents?
}
