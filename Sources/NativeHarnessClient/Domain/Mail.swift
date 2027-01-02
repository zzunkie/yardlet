import Foundation

enum MailProvider: String, Codable, Hashable, Sendable {
    case gmail
    case outlook
    case imap

    var serviceName: String {
        switch self {
        case .gmail: "Gmail"
        case .outlook: "Outlook"
        case .imap: "IMAP"
        }
    }
}

struct MailAccount: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let address: String
    let provider: MailProvider
    var connectorSlug: String? = nil
    var service: String? = nil
    var needsSignIn: Bool? = nil

    var serviceName: String { service ?? provider.serviceName }

    var shortName: String {
        address.split(separator: "@", maxSplits: 1).first.map(String.init) ?? address
    }
}

struct MailAddress: Codable, Hashable, Sendable {
    var name: String?
    var address: String

    init(name: String? = nil, address: String) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmed?.isEmpty == false ? trimmed : nil
        self.address = address
    }

    var displayName: String { name ?? address }
}

enum MailFolderRole: Int, Codable, Comparable, Hashable, Sendable {
    case inbox, starred, sent, drafts, archive, spam, trash, label

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var isSetAside: Bool { self == .spam || self == .trash }
}

struct MailFolder: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var role: MailFolderRole
    var unreadCount: Int?
    var depth: Int = 0
    var within: String? = nil
}

enum MailboxSelection: Hashable, Sendable {
    case allInboxes
    case promotions
    case folder(accountID: UUID, folderID: String)

    var accountID: UUID? {
        if case let .folder(accountID, _) = self { return accountID }
        return nil
    }
}

struct MailThreadKey: Hashable, Codable, Sendable {
    let accountID: UUID
    let threadID: String
}

struct MailThreadSummary: Identifiable, Codable, Hashable, Sendable {
    let id: MailThreadKey
    var subject: String
    var senders: [MailAddress]
    var snippet: String
    var date: Date
    var messageCount: Int
    var isUnread: Bool
    var isStarred: Bool
    var hasAttachments: Bool
    var hasDraft: Bool
    var folderIDs: [String]? = nil
    var recipients: [MailAddress]? = nil
}

struct MailAttachment: Identifiable, Codable, Hashable, Sendable {
    let id: String
    @OutsideName var name: String
    var size: Int
    var mimeType: String
}

struct MailMessage: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var from: MailAddress
    var to: [MailAddress]
    var cc: [MailAddress]
    var bcc: [MailAddress] = []
    var date: Date
    var subject: String
    var snippet: String
    var text: String
    var html: String?
    var attachments: [MailAttachment]
    var isDraft: Bool
    var isUnread: Bool
    var messageID: String? = nil
    var references: String? = nil
    var replyTo: [MailAddress] = []
    var unsubscribe: MailUnsubscribe? = nil
}

struct MailThread: Codable, Hashable, Sendable {
    var summary: MailThreadSummary
    var messages: [MailMessage]
    var webURL: URL?
    var gmailThreadID: String? = nil
}

struct MailPage: Codable, Sendable {
    var threads: [MailThreadSummary]
    var nextPageToken: String?
}

enum MailThreadChange: Codable, Hashable, Sendable {
    case read(Bool)
    case starred(Bool)
    case archived
    case notSpam
    case untrash
    case trashed
    case spam
    case moved(from: String, to: String)

    var movesThread: Bool {
        switch self {
        case .read, .starred: false
        case .archived, .notSpam, .untrash, .trashed, .spam, .moved: true
        }
    }

    var needsMovingAbility: Bool {
        switch self {
        case .trashed, .spam, .moved: true
        case .read, .starred, .archived, .notSpam, .untrash: false
        }
    }
}

struct MailChanges: Codable, Equatable, Sendable {
    var cursor: String
    var changed: Bool
    var arrivedThreadIDs: [String]
}

struct MailFailure: Error, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case signInRequired
        case unavailable
        case gone
    }

    var kind: Kind
    var message: String

    static var gone: MailFailure {
        MailFailure(kind: .gone, message: L10n.string("This message is no longer in the account."))
    }

    static var draftGone: MailFailure {
        MailFailure(kind: .gone, message: L10n.string(
            "This draft is no longer in the account. It was sent or deleted somewhere else. To send it as a new message, press Send again."))
    }

    static var openElsewhere: MailFailure {
        MailFailure(kind: .unavailable,
                    message: L10n.string("This draft is open in another window. Go on there, or close it there first."))
    }

    static var unsupported: MailFailure {
        MailFailure(kind: .unavailable, message: L10n.string("This account can't do that here."))
    }

    static var otherAccount: MailFailure {
        MailFailure(kind: .unavailable, message: L10n.string("Mail moves only to a mailbox of the same account."))
    }

    static var noSuchFolder: MailFailure {
        MailFailure(kind: .gone, message: L10n.string("This mailbox is no longer in the account."))
    }

    static var accountGone: MailFailure {
        MailFailure(kind: .unavailable, message: L10n.string("This account is no longer in the mailbox."))
    }

    static var perhapsSent: String {
        L10n.string("This message may already have been sent. Check your sent mail before you send it again.")
    }
}

extension MailFailure: LocalizedError {
    var errorDescription: String? { message }
}

struct MailSentDraft: Hashable, Sendable {
    var draftKept: Bool
}

protocol MailAccountTransport: Sendable {
    func folders() async throws -> [MailFolder]
    func inbox(pageToken: String?) async throws -> MailPage
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage
    func search(_ query: String, pageToken: String?) async throws -> MailPage
    func thread(_ threadID: String) async throws -> MailThread
    func change(_ threadID: String, _ change: MailThreadChange) async throws
    var abilities: MailAbilities { get }
    func inbox(_ part: MailInboxPart, pageToken: String?) async throws -> MailPage
    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult
    func undo(_ threadIDs: [String], _ change: MailThreadChange, messages: [String: [MailMovedMessages]]) async -> MailChangeResult
    func find(_ query: MailSearchQuery, pageToken: String?) async throws -> MailPage
    func createFolder(_ name: String, under parentID: String?) async throws -> String
    func renameFolder(_ folderID: String, to name: String) async throws
    func deleteFolder(_ folderID: String) async throws
    func messageCount(in folderID: String) async throws -> Int
    func emptyFolder(_ folderID: String) async throws -> MailEmptyResult
    func folderWebURL(_ folder: MailFolder) async -> URL?
    func saveDraft(_ composition: MailComposition) async throws -> String
    func sendDraft(_ draftID: String) async throws -> MailSentDraft
    func discardDraft(_ draftID: String) async throws
    func draftID(forMessage messageID: String) async throws -> String
    func changeCursor() async throws -> String
    func changes(since cursor: String) async throws -> MailChanges
    var readsAttachments: Bool { get }
    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data
}

extension MailAccountTransport {
    var readsAttachments: Bool { false }

    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        throw MailFailure(kind: .unavailable, message: L10n.string("This file can't be opened here."))
    }
}

struct SignedOutMailTransport: MailAccountTransport {
    var message: String? = nil

    private var refusal: MailFailure {
        MailFailure(kind: .signInRequired, message: message ?? L10n.string("Sign in to this account again in Settings › Connectors."))
    }

    func folders() async throws -> [MailFolder] { throw refusal }
    func inbox(pageToken: String?) async throws -> MailPage { throw refusal }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { throw refusal }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { throw refusal }
    func thread(_ threadID: String) async throws -> MailThread { throw refusal }
    func change(_ threadID: String, _ change: MailThreadChange) async throws { throw refusal }
    func saveDraft(_ composition: MailComposition) async throws -> String { throw refusal }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { throw refusal }
    func discardDraft(_ draftID: String) async throws { throw refusal }
    func draftID(forMessage messageID: String) async throws -> String { throw refusal }
    func changeCursor() async throws -> String { throw refusal }
    func changes(since cursor: String) async throws -> MailChanges { throw refusal }
}

enum MailReadSync {
    static let marksOpenedThreadsRead = true
}

enum MailAddressList {
    static func joined(_ text: String) -> String {
        let ends = CharacterSet(charactersIn: " ,;")
        return text.split { $0.isNewline || $0 == "\t" }.map { line in
            let line = line.trimmingCharacters(in: ends)
            let words = line.split(separator: " ")
            guard !line.contains(where: { "<\"".contains($0) }), words.allSatisfy({ $0.contains("@") }) else { return line }
            return words.map { $0.trimmingCharacters(in: ends) }.joined(separator: ", ")
        }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func parse(_ header: String) -> [MailAddress] {
        var entries: [String] = []
        var current = ""
        var inQuotes = false
        var inAngle = false
        var escaped = false
        for character in header {
            if escaped { current.append(character); escaped = false; continue }
            switch character {
            case "\\" where inQuotes: escaped = true; continue
            case "\"": inQuotes.toggle()
            case "<" where !inQuotes: inAngle = true
            case ">" where !inQuotes: inAngle = false
            case "," where !inQuotes && !inAngle, ";" where !inQuotes && !inAngle:
                entries.append(current)
                current = ""
                continue
            default: break
            }
            current.append(character)
        }
        entries.append(current)
        return entries.compactMap(address)
    }

    private static func address(_ entry: String) -> MailAddress? {
        var text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = text.firstIndex(of: ":"), !text[..<colon].contains("<"), !text[..<colon].contains("@") {
            text = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
            let address = text[text.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            guard address.contains("@") else { return nil }
            let name = text[..<open].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return MailAddress(name: name, address: address)
        }
        guard text.contains("@"), !text.contains(" ") else { return nil }
        return MailAddress(address: text)
    }
}
