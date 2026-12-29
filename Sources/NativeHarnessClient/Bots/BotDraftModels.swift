import Crypto
import Foundation

enum BotDraftKind: String, CaseIterable, Equatable, Sendable {
    case mail
    case invite
    case message
    case post

    var needsRecipients: Bool { self != .post }
}

struct BotDraftAttachment: Equatable, Sendable {
    var location: String
    var name: String
    var size: Int?
    var digest: String

    init(location: String, name: String? = nil, size: Int? = nil, digest: String = "") {
        self.location = location
        self.name = name ?? URL(filePath: location).lastPathComponent
        self.size = size
        self.digest = digest
    }
}

struct BotDraftContent: Equatable, Sendable {
    var kind: BotDraftKind
    var channel: String
    var recipients: [String]
    var cc: [String] = []
    var bcc: [String] = []
    var subject: String
    var body: String
    var attachments: [BotDraftAttachment] = []

    init(kind: BotDraftKind, channel: String, recipients: [String], cc: [String] = [], bcc: [String] = [],
         subject: String, body: String, attachments: [BotDraftAttachment] = []) {
        self.kind = kind
        self.channel = channel
        self.recipients = recipients
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.attachments = attachments
    }

    var everyone: [String] { recipients + cc + bcc }

    var fingerprint: String {
        var fields = [kind.rawValue, channel, subject, body]
        for list in [recipients, cc, bcc] { fields += ["\(list.count)"] + list }
        fields.append("\(attachments.count)")
        for file in attachments { fields += [file.location, file.name, file.size.map(String.init) ?? "-", file.digest] }
        let framed = fields.map { "\($0.utf8.count):\($0)" }.joined(separator: ";")
        return SHA256.hash(data: Data(framed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func address(_ recipient: String) -> String {
        let parsed = MailAddressList.parse(recipient)
        let text = parsed.count == 1 ? parsed[0].address : recipient
        return text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

enum BotDraftStatus: String, Equatable, Sendable {
    case waiting
    case counting
    case sending
    case sent
    case failed
    case uncertain
    case discarded

    var isOpen: Bool { self == .waiting || self == .counting || self == .failed || self == .uncertain }
}

enum BotDraftApprover: String, Equatable, Sendable { case button, word }

enum BotDraftCardAction: String, Equatable, Sendable {
    case send = "bot_draft_send"
    case dontSend = "bot_draft_dont_send"
    case sendByWord = "bot_draft_send_by_word"
}

struct BotDraftRisk: Equatable, Sendable {
    var recipientCount: Int
    var firstTimeRecipients: [String]
    var attachmentCount: Int
    var fromOutsideContent: Bool
}

struct BotDraft: Equatable, Sendable, Identifiable {
    var id: String
    var botID: String
    var content: BotDraftContent
    var status: BotDraftStatus = .waiting
    var createdAt: Date
    var updatedAt: Date
    var shownAt: Date
    var approvedFingerprint: String?
    var approvedBy: BotDraftApprover?
    var dispatchAt: Date?
    var sendID: String
    var attempts = 0
    var tainted: Bool
    var source: BotSourceRef?
    var firstTimeRecipients: [String] = []
    var outcome: String?
    var sentReference: String?

    var risk: BotDraftRisk {
        BotDraftRisk(recipientCount: content.everyone.count, firstTimeRecipients: firstTimeRecipients,
                     attachmentCount: content.attachments.count, fromOutsideContent: tainted)
    }
}

enum BotDraftSendResult: Equatable, Sendable {
    case sent(reference: String?)
    case notSent(String)
    case unknown(String)
}

protocol BotDraftFileReading: Sendable {
    func read(_ location: String) async throws -> (size: Int, digest: String)
}

struct BotDraftLocalFiles: BotDraftFileReading {
    func read(_ location: String) async throws -> (size: Int, digest: String) {
        let url = URL(filePath: location)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw BotDraftRefusal.attachmentUnreadable(location)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var size = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
            size += chunk.count
        }
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

protocol BotDraftSending: Sendable {
    func send(_ content: BotDraftContent, sendID: String) async throws -> BotDraftSendResult
}

enum BotDraftRefusal: Error, Equatable, Sendable {
    case notOutgoing(String)
    case noRecipients
    case badAddress(String)
    case attachmentUnreadable(String)
    case empty
    case notFound(String)
    case notOpen(BotDraftStatus)
    case needsCheck
}
