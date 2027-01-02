import Foundation
import YardletRemote

enum RemoteMailWire {
    struct Accounts: Codable, Equatable {
        var accounts: [MailAccount]
        var abilities: [String: Abilities]? = nil
        var favorites: [MailFavorite]? = nil
    }

    struct Abilities: Codable, Equatable {
        var movesThreads: Bool?
        var managesFolders: Bool?
        var canEmptyFolder: Bool?
        var supportsPromotionsSplit: Bool?
        var searchesByConditions: Bool?
        var folderDeletion: MailFolderDeletion?
        var readsAttachments: Bool?

        init(_ abilities: MailAbilities, readsAttachments: Bool) {
            movesThreads = abilities.movesThreads
            managesFolders = abilities.managesFolders
            canEmptyFolder = abilities.canEmptyFolder
            supportsPromotionsSplit = abilities.supportsPromotionsSplit
            searchesByConditions = abilities.searchesByConditions
            folderDeletion = abilities.folderDeletion
            self.readsAttachments = readsAttachments
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            movesThreads = try? values.decodeIfPresent(Bool.self, forKey: .movesThreads)
            managesFolders = try? values.decodeIfPresent(Bool.self, forKey: .managesFolders)
            canEmptyFolder = try? values.decodeIfPresent(Bool.self, forKey: .canEmptyFolder)
            supportsPromotionsSplit = try? values.decodeIfPresent(Bool.self, forKey: .supportsPromotionsSplit)
            searchesByConditions = try? values.decodeIfPresent(Bool.self, forKey: .searchesByConditions)
            folderDeletion = try? values.decodeIfPresent(MailFolderDeletion.self, forKey: .folderDeletion)
            readsAttachments = try? values.decodeIfPresent(Bool.self, forKey: .readsAttachments)
        }

        var mailbox: MailAbilities {
            MailAbilities(movesThreads: movesThreads == true, managesFolders: managesFolders == true,
                          canEmptyFolder: canEmptyFolder == true, supportsPromotionsSplit: supportsPromotionsSplit == true,
                          searchesByConditions: searchesByConditions == true,
                          folderDeletion: folderDeletion ?? .deletesMessages)
        }
    }

    struct ChangeResult: Codable, Equatable {
        struct Done: Codable, Equatable {
            var asked: String?
            var threadID: String
            var undo: MailThreadChange?
            var messages: [MailMovedMessages]? = nil
            var unchanged: Bool? = nil

            init(_ done: MailChangeResult.Done, asked: String) {
                self.asked = asked
                threadID = done.threadID
                undo = done.undo
                messages = done.messages
                unchanged = done.isUnchanged ? true : nil
            }

            var result: MailChangeResult.Done {
                MailChangeResult.Done(threadID: threadID, undo: undo, messages: messages, isUnchanged: unchanged == true)
            }
        }

        struct Failed: Codable, Equatable {
            var threadID: String
            var gone: Bool?
            var signIn: Bool?
            var message: String
            var partly: Done? = nil
        }

        var done: [Done]
        var failed: [Failed]

        init(_ result: MailChangeResult) {
            done = result.done.map { Done($0.value, asked: $0.key) }
                .sorted { ($0.asked ?? $0.threadID) < ($1.asked ?? $1.threadID) }
            failed = result.failed.map { id, failure in
                Failed(threadID: id, gone: failure.kind == .gone ? true : nil,
                       signIn: failure.kind == .signInRequired ? true : nil, message: failure.message,
                       partly: result.partly[id].map { Done($0, asked: id) })
            }.sorted { $0.threadID < $1.threadID }
        }

        func result(asked: [String]) -> MailChangeResult {
            var result = MailChangeResult()
            let wanted = Set(asked)
            for item in done where wanted.contains(item.asked ?? item.threadID) {
                result.done[item.asked ?? item.threadID] = item.result
            }
            for item in failed where wanted.contains(item.threadID) {
                let kind: MailFailure.Kind = item.signIn == true ? .signInRequired : item.gone == true ? .gone : .unavailable
                result.failed[item.threadID] = MailFailure(kind: kind, message: item.message)
                result.partly[item.threadID] = item.partly?.result
            }
            let told = Set(result.done.keys).union(result.failed.keys)
            for id in asked where !told.contains(id) {
                result.failed[id] = MailFailure(kind: .unavailable, message: L10n.string("The mailbox's answer could not be read."))
            }
            return result
        }
    }

    struct Count: Codable, Equatable {
        var count: Int
    }

    struct Emptied: Codable, Equatable {
        var deleted: Int
        var failed: Int
    }

    struct Favorites: Codable, Equatable {
        var favorites: [MailFavorite]
        var base: [MailFavorite]? = nil
        var applied: Bool? = nil
    }

    struct Composition: Codable, Equatable {
        struct InlineImage: Codable, Equatable {
            var contentID: String
            var filename: String
            var mimeType: String
            var fileIndex: Int
        }

        var kind: MailComposition.Kind
        var threadID: String?
        var draftID: String?
        var to: String
        var cc: String
        var bcc: String
        var subject: String
        var body: String
        var htmlBody: String? = nil
        var inlineImages: [InlineImage]? = nil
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
            htmlBody = composition.htmlBody
            let inline = composition.inlineImages.enumerated().map { offset, image in
                InlineImage(contentID: image.contentID, filename: image.filename, mimeType: image.mimeType,
                            fileIndex: composition.attachments.count + offset)
            }
            inlineImages = inline.isEmpty ? nil : inline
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
            let inlineIndices = Set((inlineImages ?? []).map(\.fileIndex))
            let regularFiles = files.enumerated().compactMap { inlineIndices.contains($0.offset) ? nil : $0.element }
            let resolvedInline: [MailInlineImage] = (inlineImages ?? []).compactMap { image in
                guard files.indices.contains(image.fileIndex) else { return nil }
                return MailInlineImage(contentID: image.contentID, filename: image.filename,
                                       mimeType: image.mimeType, fileURL: files[image.fileIndex])
            }
            let sanitizedHTML = htmlBody.map(MailRichText.sanitizeHTML).flatMap { $0.isEmpty ? nil : $0 }
            var composition = MailComposition(accountID: accountID, kind: kind, threadID: threadID, draftID: draftID, to: to,
                                              cc: cc, bcc: bcc, subject: subject, body: body, htmlBody: sanitizedHTML,
                                              inlineImages: resolvedInline, inReplyTo: inReplyTo,
                                              references: references, attachments: regularFiles,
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
        var threadIDs: [String]? = nil
        var undoes: Bool? = nil
        var messages: [String: [MailMovedMessages]]? = nil
        var part: MailInboxPart? = nil
        var search: MailSearchQuery? = nil
        var name: String? = nil
        var folderID: String? = nil
        var parentID: String? = nil
        var attachment: MailAttachment? = nil
        var limit: Int? = nil
        var offset: Int? = nil
        var favorites: [MailFavorite]? = nil
    }

    struct Value: Codable, Equatable {
        var value: String
    }

    static func encode<Value: Encodable>(_ value: Value) -> Data { RemoteCalendarWire.encode(value) }

    static func decode<Value: Decodable>(_ type: Value.Type, _ data: Data?) throws -> Value {
        try RemoteCalendarWire.decode(type, data)
    }
}
