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
                                                  "changes", "changeMany", "find", "createFolder", "renameFolder",
                                                  "deleteFolder", "messageCount", "emptyFolder", "folderWebURL",
                                                  "attachment", "setFavorites"]
    public static let mailCommands: Set<String> = ["change", "saveDraft", "sendDraft", "discardDraft", "changeMany",
                                                   "createFolder", "renameFolder", "deleteFolder", "emptyFolder",
                                                   "setFavorites"]
    public static let maxMailCalendarCallBytes = 1_048_576
    public static let maxMailFileBytes = 150 * 1024 * 1024
    public static let maxMailChangeThreads = 1_000
    public static let mailFileHeldFor: Duration = .seconds(60)
    public static let maxMailFileReads = 4
}

public struct RemoteMailFile: Equatable, Sendable {
    public var name: String
    public var mediaType: String
    public var data: Data

    public init(name: String, mediaType: String, data: Data) {
        self.name = name
        self.mediaType = mediaType
        self.data = data
    }
}

struct RemoteMailFileCall: Decodable, Equatable {
    struct File: Decodable, Equatable {
        var id: String
    }

    var accountID: String
    var messageID: String
    var attachment: File
    var limit: Int
    var offset: Int

    var key: String { [accountID, messageID, attachment.id, String(limit)].joined(separator: "\u{0}") }
}
