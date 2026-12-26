import Foundation
import YardletRemote

enum RemoteMailWire {
    struct Accounts: Codable, Equatable {
        var accounts: [MailAccount]
    }

    struct Composition: Codable, Equatable {
        var kind: MailComposition.Kind
        var threadID: String?
        var draftID: String?
        var to: String
        var cc: String
        var bcc: String
        var subject: String
        var body: String
        var replyToMessageID: String?
        var inReplyTo: String?
        var references: String?
        var forwardedMessageID: String?
        var keepsDraftFiles: Bool
        var originalFiles: [String]?
        var savedFiles: [Int]?

        init(_ composition: MailComposition) {
            kind = composition.kind
            threadID = composition.threadID
            draftID = composition.draftID
            to = composition.to
            cc = composition.cc
            bcc = composition.bcc
            subject = composition.subject
            body = composition.body
            replyToMessageID = composition.replyToMessageID
            inReplyTo = composition.inReplyTo
            references = composition.references
            forwardedMessageID = composition.forwardedMessageID
            keepsDraftFiles = composition.keepsDraftFiles
            originalFiles = composition.originalFiles
            savedFiles = composition.savedFiles.map { saved in
                composition.attachments.indices.filter { saved.contains(composition.attachments[$0]) }
            }
        }

        func composition(accountID: UUID, files: [URL]) -> MailComposition {
            var composition = MailComposition(accountID: accountID, kind: kind, threadID: threadID, draftID: draftID, to: to,
                                              cc: cc, bcc: bcc, subject: subject, body: body, inReplyTo: inReplyTo,
                                              references: references, attachments: files,
                                              forwardedMessageID: forwardedMessageID)
            composition.replyToMessageID = replyToMessageID
            composition.keepsDraftFiles = keepsDraftFiles
            composition.originalFiles = originalFiles
            composition.savedFiles = savedFiles.map { $0.filter(files.indices.contains).map { files[$0] } }
            return composition
        }
    }

    struct Call: Codable, Equatable {
        var accountID: UUID
        var pageToken: String? = nil
        var folder: MailFolder? = nil
        var query: String? = nil
        var threadID: String? = nil
        var change: MailThreadChange? = nil
        var draftID: String? = nil
        var messageID: String? = nil
        var cursor: String? = nil
        var composition: Composition? = nil
    }

    struct Value: Codable, Equatable {
        var value: String
    }

    static func encode<Value: Encodable>(_ value: Value) -> Data { RemoteCalendarWire.encode(value) }

    static func decode<Value: Decodable>(_ type: Value.Type, _ data: Data?) throws -> Value {
        try RemoteCalendarWire.decode(type, data)
    }
}
