import Foundation

public struct RemoteMailCalendarState: Codable, Equatable, Sendable {
    public var calendar: Bool
    public var mailbox: Bool
    public var permitted: Bool

    public init(calendar: Bool = false, mailbox: Bool = false, permitted: Bool = false) {
        self.calendar = calendar
        self.mailbox = mailbox
        self.permitted = permitted
    }
}

extension RemoteProtocol {
    public static let calendarActions: Set<String> = ["accounts", "calendars", "events", "respond"]
    public static let calendarCommands: Set<String> = ["respond"]
    public static let mailActions: Set<String> = ["accounts", "folders", "inbox", "list", "search", "thread", "change",
                                                  "saveDraft", "sendDraft", "discardDraft", "draftID", "changeCursor",
                                                  "changes"]
    public static let mailCommands: Set<String> = ["change", "saveDraft", "sendDraft", "discardDraft"]
    public static let maxMailCalendarCallBytes = 1_048_576
}
