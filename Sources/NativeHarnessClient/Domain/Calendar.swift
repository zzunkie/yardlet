import Foundation

enum CalendarProvider: String, Codable, Hashable, Sendable {
    case google
    case outlook
    case apple

    var serviceName: String {
        switch self {
        case .google: "Google Calendar"
        case .outlook: "Outlook Calendar"
        case .apple: "Apple Calendar"
        }
    }

    var answersInvitations: Bool { self != .apple }
}

struct CalendarAccount: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let provider: CalendarProvider
    var address: String?
    var connectorSlug: String? = nil
    var needsSignIn: Bool? = nil

    var displayName: String { address ?? provider.serviceName }
}

struct CalendarKey: Codable, Hashable, Sendable {
    let accountID: UUID
    let calendarID: String
}

struct CalendarInfo: Identifiable, Codable, Hashable, Sendable {
    let id: CalendarKey
    var name: String
    var serviceName: String? = nil
    var color: String? = nil
    var isPrimary = false
    var isShownByDefault = true
    var source: String? = nil
}

enum CalendarResponse: String, Codable, Hashable, Sendable {
    case needsAction
    case accepted
    case declined
    case tentative
}

struct CalendarPerson: Codable, Hashable, Sendable {
    var name: String?
    var email: String?
    var response: CalendarResponse?

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return email ?? ""
    }
}

struct CalendarEventKey: Codable, Hashable, Sendable {
    let calendar: CalendarKey
    let eventID: String
    var occurrence: Date? = nil
}

struct CalendarEvent: Identifiable, Codable, Hashable, Sendable {
    let id: CalendarEventKey
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String? = nil
    var notes: String? = nil
    var organizer: CalendarPerson? = nil
    var attendees: [CalendarPerson] = []
    var response: CalendarResponse? = nil
    var conferenceURL: URL? = nil
    var webURL: URL? = nil

    static let notesLimit = 4_000

    var awaitsAnswer: Bool { response == .needsAction }

    func overlaps(_ range: DateInterval) -> Bool {
        start < range.end && end > range.start
    }
}

struct CalendarFailure: Error, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case signInRequired
        case unavailable
    }

    var kind: Kind
    var message: String
}

extension CalendarFailure: LocalizedError {
    var errorDescription: String? { message }
}

protocol CalendarAccountTransport: Sendable {
    func calendars() async throws -> [CalendarInfo]
    func events(in calendar: CalendarInfo, from start: Date, to end: Date) async throws -> [CalendarEvent]
    func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws
}

struct SignedOutCalendarTransport: CalendarAccountTransport {
    private var refusal: CalendarFailure {
        CalendarFailure(kind: .signInRequired, message: L10n.string("Sign in to this account again in Settings › Connectors."))
    }

    func calendars() async throws -> [CalendarInfo] { throw refusal }
    func events(in calendar: CalendarInfo, from start: Date, to end: Date) async throws -> [CalendarEvent] { throw refusal }
    func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws { throw refusal }
}

extension DateInterval {
    func contains(_ other: DateInterval) -> Bool {
        start <= other.start && end >= other.end
    }
}
