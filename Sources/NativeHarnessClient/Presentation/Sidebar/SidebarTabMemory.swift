import Foundation

struct SidebarTabMemory: Codable, Equatable, Sendable {
    struct MailFolder: Codable, Hashable, Sendable {
        let accountID: UUID
        let folderID: String

        var selection: MailboxSelection { .folder(accountID: accountID, folderID: folderID) }
    }

    static let key = "YardletSidebarTabs"

    var mailThread: MailThreadKey?
    var mailFolder: MailFolder?
    var calendarSpan: String?

    var mailbox: MailboxSelection {
        mailFolder?.selection ?? .allInboxes
    }

    mutating func remember(_ mailbox: MailboxSelection) {
        if case let .folder(accountID, folderID) = mailbox {
            mailFolder = MailFolder(accountID: accountID, folderID: folderID)
        } else {
            mailFolder = nil
        }
    }

    init() {}

    init(_ data: Data?) {
        self = data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    var data: Data? { try? JSONEncoder().encode(self) }

    static func stored(in defaults: UserDefaults = .standard) -> Self { Self(defaults.data(forKey: key)) }
}
