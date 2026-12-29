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
    var name: String
    var size: Int?
    var digest: String
}

struct BotDraftContent: Equatable, Sendable {
    var kind: BotDraftKind
    var channel: String
    var recipients: [String]
    var subject: String
    var body: String
    var attachments: [BotDraftAttachment] = []

    var fingerprint: String {
        var fields = [kind.rawValue, channel, subject, body, "\(recipients.count)"] + recipients
        fields.append("\(attachments.count)")
        for file in attachments { fields += [file.name, file.size.map(String.init) ?? "-", file.digest] }
        let framed = fields.map { "\($0.utf8.count):\($0)" }.joined(separator: ";")
        return SHA256.hash(data: Data(framed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func address(_ recipient: String) -> String {
        var text = recipient
        if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
            text = String(text[text.index(after: open)..<close])
        }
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
        BotDraftRisk(recipientCount: content.recipients.count, firstTimeRecipients: firstTimeRecipients,
                     attachmentCount: content.attachments.count, fromOutsideContent: tainted)
    }
}

enum BotDraftSendResult: Equatable, Sendable {
    case sent(reference: String?)
    case notSent(String)
    case unknown(String)
}

protocol BotDraftSending: Sendable {
    func send(_ content: BotDraftContent, sendID: String) async throws -> BotDraftSendResult
}

enum BotDraftRefusal: Error, Equatable, Sendable {
    case notOutgoing(String)
    case noRecipients
    case empty
    case notFound(String)
    case notOpen(BotDraftStatus)
    case needsCheck
}
