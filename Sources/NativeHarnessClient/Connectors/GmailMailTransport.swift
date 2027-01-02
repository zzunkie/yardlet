import Foundation
import YardletAgentTools

struct GmailMailTransport: MailAccountTransport {
    let api: GmailAPI
    let account: MailAccount
    static let parallelReads = 5
    static let pageSize = 50

    func inbox(pageToken: String?) async throws -> MailPage {
        try await inbox(.all, pageToken: pageToken)
    }

    static let promotionsQuery = "category:promotions OR category:social"

    func inbox(_ part: MailInboxPart, pageToken: String?) async throws -> MailPage {
        var query = [URLQueryItem(name: "labelIds", value: "INBOX")]
        switch part {
        case .all: break
        case .primary: query.append(URLQueryItem(name: "q", value: "-category:promotions -category:social"))
        case .promotions: query.append(URLQueryItem(name: "q", value: Self.promotionsQuery))
        }
        return try await list(query, pageToken: pageToken)
    }

    func find(_ search: MailSearchQuery, pageToken: String?) async throws -> MailPage {
        var query = [URLQueryItem(name: "q", value: search.gmailQuery())]
        if let folder = search.folderID, folder != Self.allMail {
            query.append(URLQueryItem(name: "labelIds", value: try GmailAPI.segment(folder)))
            if folder == "SPAM" || folder == "TRASH" { query.append(URLQueryItem(name: "includeSpamTrash", value: "true")) }
        }
        return try await list(query, pageToken: pageToken)
    }

    func folders() async throws -> [MailFolder] {
        let json = try await api.get("users/me/labels")
        let labels = json["labels"]?.arrayValue ?? []
        var folders = Self.systemFolders
        async let inbox = count("INBOX", unread: true)
        async let spam = count("SPAM", unread: true)
        async let drafts = count("DRAFT", unread: false)
        let counts = await ["INBOX": inbox, "SPAM": spam, "DRAFT": drafts]
        for index in folders.indices { folders[index].unreadCount = counts[folders[index].id] ?? nil }
        let user = labels.filter { $0["type"]?.stringValue == "user" && $0["labelListVisibility"]?.stringValue != "labelHide" }
            .compactMap { label -> (id: String, path: String)? in
                guard let id = label["id"]?.stringValue, let name = label["name"]?.stringValue else { return nil }
                return (id, name)
            }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        folders += user.map { label in
            let parts = label.path.split(separator: "/")
            return MailFolder(id: label.id, name: parts.last.map(String.init) ?? label.path, role: .label,
                              depth: max(parts.count - 1, 0))
        }
        return folders
    }

    static let allMail = "ALL"
    static var systemFolders: [MailFolder] {
        [MailFolder(id: "INBOX", name: L10n.string("Mail inbox"), role: .inbox),
         MailFolder(id: "STARRED", name: L10n.string("Mail starred"), role: .starred),
         MailFolder(id: "SENT", name: L10n.string("Mail sent"), role: .sent),
         MailFolder(id: "DRAFT", name: L10n.string("Mail drafts"), role: .drafts),
         MailFolder(id: allMail, name: L10n.string("Mail all mail"), role: .archive),
         MailFolder(id: "SPAM", name: L10n.string("Mail spam"), role: .spam),
         MailFolder(id: "TRASH", name: L10n.string("Mail trash"), role: .trash)]
    }

    private func count(_ label: String, unread: Bool) async -> Int? {
        guard let json = try? await api.get("users/me/labels/\(label)") else { return nil }
        return Self.integer(json[unread ? "threadsUnread" : "threadsTotal"])
    }

    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage {
        var query: [URLQueryItem] = []
        if folder.id != Self.allMail { query.append(URLQueryItem(name: "labelIds", value: try GmailAPI.segment(folder.id))) }
        if folder.role.isSetAside { query.append(URLQueryItem(name: "includeSpamTrash", value: "true")) }
        return try await list(query, pageToken: pageToken)
    }

    func search(_ query: String, pageToken: String?) async throws -> MailPage {
        try await list([URLQueryItem(name: "q", value: query)], pageToken: pageToken)
    }

    func thread(_ threadID: String) async throws -> MailThread {
        let json = try await api.get("users/me/threads/\(try GmailAPI.segment(threadID))",
                                     [URLQueryItem(name: "format", value: "full")])
        let messages = (json["messages"]?.arrayValue ?? []).map(GmailMessage.init(json:))
        guard let summary = Self.summary(threadID: threadID, messages: messages, account: account) else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This message could not be read"))
        }
        return MailThread(summary: summary, messages: try await withPictures(messages), webURL: webURL(threadID))
    }

    private func withPictures(_ messages: [GmailMessage]) async throws -> [MailMessage] {
        var read: [MailMessage] = []
        var files: [MailPictures.File<GmailMessage.Attachment>] = []
        for json in messages {
            guard let message = Self.message(json) else { continue }
            let names = MailPictures.names(in: message.html)
            if !names.isEmpty {
                let parts = GmailMessage.parts(json.json["payload"], readText: false, includeUnnamed: true).attachments
                files += parts.filter { part in
                    part.file.mimeType.hasPrefix("image/") && part.contentID.map { names.contains(MailPictures.name($0)) } == true
                }.map { .init(message: read.count, size: $0.file.size, content: $0) }
            }
            read.append(message)
        }
        let ids = read.map(\.id)
        let pictures = try await MailPictures.load(files) { [api] file in
            (file.message, MailPictures.name(file.content.contentID ?? ""),
             try await api.attachmentData(messageID: ids[file.message], attachment: file.content.file,
                                          inlineContent: file.content.content, limit: MailPictures.pictureLimit))
        }
        for (index, found) in Dictionary(grouping: pictures, by: \.0) {
            let named = Dictionary(found.map { ($0.1, $0.2) }, uniquingKeysWith: { first, _ in first })
            let placed = MailPictures.placing(named, in: read[index].html)
            read[index].html = placed.html
            let shown = Set(files.filter { $0.message == index && $0.content.contentID.map { placed.names.contains(MailPictures.name($0)) } == true }
                .map(\.content.file.id))
            read[index].attachments.removeAll { shown.contains($0.id) }
        }
        return read
    }

    var readsAttachments: Bool { true }

    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        let wire = Double(max(1, ((min(max(0, file.size), MailAttachmentDownload.largestBytes) + 2) / 3) * 4))
        return try await api.attachmentData(messageID: messageID, attachment: file, limit: limit,
                                            progress: { progress(min(1, Double($0) / wire)) })
    }

    func change(_ threadID: String, _ change: MailThreadChange) async throws {
        let path = "users/me/threads/\(try GmailAPI.segment(threadID))"
        let labels: (add: [String], remove: [String])
        switch change {
        case .untrash, .moved("TRASH", _):
            _ = try await api.post(path + "/untrash", .object([:]))
            guard case let .moved(_, to) = change else { return }
            labels = to == Self.allMail ? ([], ["INBOX"]) : ([to], to == "SPAM" ? ["INBOX"] : [])
        case .trashed, .moved(_, "TRASH"):
            _ = try await api.post(path + "/trash", .object([:]))
            return
        case .read(true): labels = ([], ["UNREAD"])
        case .read(false): labels = (["UNREAD"], [])
        case .starred(true): labels = (["STARRED"], [])
        case .starred(false): labels = ([], ["STARRED"])
        case .archived: labels = ([], ["INBOX"])
        case .notSpam: labels = (["INBOX"], ["SPAM"])
        case .spam: labels = (["SPAM"], ["INBOX"])
        case let .moved(from, to):
            let added = to == Self.allMail ? [] : [to]
            let removed = (from == Self.allMail || from == to ? [] : [from]) + (to == "SPAM" && from != "INBOX" ? ["INBOX"] : [])
            labels = (added, removed)
        }
        let add = labels.add.filter { !Self.fixedLabels.contains($0) }
        let remove = labels.remove.filter { !Self.fixedLabels.contains($0) }
        guard !add.isEmpty || !remove.isEmpty else { return }
        _ = try await api.post(path + "/modify", .object([
            "addLabelIds": .array(try add.map { .string(try GmailAPI.segment($0)) }),
            "removeLabelIds": .array(try remove.map { .string(try GmailAPI.segment($0)) }),
        ]))
    }

    static let fixedLabels: Set<String> = ["SENT", "DRAFT"]

    var abilities: MailAbilities {
        MailAbilities(movesThreads: true, managesFolders: true, canEmptyFolder: false, supportsPromotionsSplit: true,
                      searchesByConditions: true, folderDeletion: .keepsMessages)
    }

    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult {
        await MailBatch.each(threadIDs, limit: Self.parallelReads) { id in
            guard change.movesThread else {
                try await self.change(id, change)
                return MailChangeResult.Done(threadID: id, undo: change.plainUndo)
            }
            let plan = GmailMovePlan(change, labels: try await self.labels(of: id))
            if let sent = plan.sent { try await self.change(id, sent) }
            return MailChangeResult.Done(threadID: id, undo: plan.undo, isUnchanged: plan.sent == nil)
        }
    }

    func saveDraft(_ composition: MailComposition) async throws -> String {
        do {
            return try await writeInThread(composition)
        } catch GmailAPI.Failure.http(status: 404, message: _) where composition.draftID != nil && !composition.keepsDraftFiles {
            var anew = composition
            anew.draftID = nil
            return try await writeInThread(anew)
        }
    }

    private func writeInThread(_ composition: MailComposition) async throws -> String {
        do {
            return try await write(composition)
        } catch GmailAPI.Failure.http(status: 404, message: _) where composition.threadID != nil {
            var alone = composition
            alone.threadID = nil
            return try await write(alone)
        }
    }

    private func write(_ composition: MailComposition) async throws -> String {
        var message = GmailOutgoingMessage()
        message.to = try GmailOutgoingMessage.validated(MailComposition.recipients(composition.to))
        message.cc = try GmailOutgoingMessage.validated(MailComposition.recipients(composition.cc))
        message.bcc = try GmailOutgoingMessage.validated(MailComposition.recipients(composition.bcc))
        message.subject = composition.subject
        message.body = composition.body
        if let html = composition.htmlBody.map(MailRichText.sanitizeHTML), !html.isEmpty {
            message.htmlBody = html
        }
        message.inReplyTo = composition.inReplyTo
        message.references = composition.references
        message.inlineImages = try composition.inlineImages.map { image in
            let data = try Data(contentsOf: image.fileURL)
            return GmailOutgoingMessage.InlineImage(contentID: image.contentID, filename: image.filename,
                                                    mimeType: image.mimeType, data: data)
        }
        message.attachments = try composition.attachments.map { try GmailAttachmentFiles.attachment($0) }
        if let forwarded = composition.forwardedMessageID { message.attachments += try await files(of: forwarded) }
        if composition.keepsDraftFiles, let id = composition.draftID,
           let current = try await api.get("users/me/drafts/\(try GmailAPI.segment(id))",
                                           [URLQueryItem(name: "format", value: "minimal")])["message"]?["id"]?.stringValue {
            message.attachments += composition.originals(among: try await files(of: current), named: \.filename)
        }
        let bytes = message.attachments.reduce(0) { $0 + $1.data.count }
            + message.inlineImages.reduce(0) { $0 + $1.data.count }
        guard bytes <= GmailAttachmentFiles.limit else { throw GmailOutgoingMessage.Problem.attachmentsTooLarge(bytes: bytes) }
        var draft: [String: ToolJSON] = [:]
        if let thread = composition.threadID { draft["threadId"] = .string(try GmailAPI.segment(thread)) }
        let answer: ToolJSON
        if message.attachments.isEmpty && message.inlineImages.isEmpty {
            draft["raw"] = .string(message.raw)
            if let id = composition.draftID {
                answer = try await api.put("users/me/drafts/\(try GmailAPI.segment(id))", .object(["message": .object(draft)]))
            } else {
                answer = try await api.post("users/me/drafts", .object(["message": .object(draft)]))
            }
        } else if let id = composition.draftID {
            answer = try await api.upload("users/me/drafts/\(try GmailAPI.segment(id))",
                                          metadata: .object(["id": .string(id), "message": .object(draft)]),
                                          message: Data(message.mime.utf8), method: "PUT")
        } else {
            answer = try await api.upload("users/me/drafts", metadata: .object(["message": .object(draft)]),
                                          message: Data(message.mime.utf8))
        }
        guard let id = answer["id"]?.stringValue else { throw GmailAPI.Failure.unreadableAnswer }
        return id
    }

    func sendDraft(_ draftID: String) async throws -> MailSentDraft {
        do {
            _ = try await api.post("users/me/drafts/send", .object(["id": .string(try GmailAPI.segment(draftID))]))
        } catch GmailAPI.Failure.http(status: 404, message: _) {
            throw MailFailure.gone
        }
        return MailSentDraft(draftKept: false)
    }

    func discardDraft(_ draftID: String) async throws {
        do {
            try await api.delete("users/me/drafts/\(try GmailAPI.segment(draftID))")
        } catch GmailAPI.Failure.http(status: 404, message: _) {}
    }

    func draftID(forMessage messageID: String) async throws -> String {
        var pageToken: String?
        repeat {
            var query = [URLQueryItem(name: "maxResults", value: "500")]
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let json = try await api.get("users/me/drafts", query)
            if let draft = json["drafts"]?.arrayValue?.first(where: { $0["message"]?["id"]?.stringValue == messageID }),
               let id = draft["id"]?.stringValue {
                return id
            }
            pageToken = json["nextPageToken"]?.stringValue
        } while pageToken != nil
        throw MailFailure(kind: .unavailable, message: L10n.string("This draft is no longer in the account."))
    }

    private func files(of messageID: String) async throws -> [GmailOutgoingMessage.Attachment] {
        var files: [GmailOutgoingMessage.Attachment] = []
        var remaining = GmailAttachmentFiles.limit
        let id = try GmailAPI.segment(messageID)
        let message = try await api.get("users/me/messages/\(id)", [URLQueryItem(name: "format", value: "full")],
                                        maximumBytes: GmailAPI.messageResponseLimit)
        for part in GmailMessage.parts(message["payload"], readText: false).attachments {
            let file = part.file
            guard file.size <= GmailAttachmentFiles.limit else {
                throw GmailOutgoingMessage.Problem.attachmentsTooLarge(bytes: file.size)
            }
            guard file.size <= remaining else {
                throw GmailOutgoingMessage.Problem.attachmentsTooLarge(bytes: GmailAttachmentFiles.limit - remaining + file.size)
            }
            let data = try await api.attachmentData(messageID: id, attachment: file, inlineContent: part.content, limit: remaining)
            remaining -= data.count
            files.append(GmailOutgoingMessage.Attachment(filename: file.name, mimeType: file.mimeType, data: data))
        }
        return files
    }

    func changeCursor() async throws -> String {
        guard let cursor = try await api.profile()["historyId"]?.stringValue else { throw GmailAPI.Failure.unreadableAnswer }
        return cursor
    }

    func changes(since cursor: String) async throws -> MailChanges {
        var next = cursor
        var changed = false
        var arrived: [String] = []
        var pageToken: String?
        repeat {
            var query = [URLQueryItem(name: "startHistoryId", value: cursor), URLQueryItem(name: "labelId", value: "INBOX")]
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let json: ToolJSON
            do {
                json = try await api.get("users/me/history", query)
            } catch GmailAPI.Failure.http(status: 404, _) {
                return MailChanges(cursor: try await changeCursor(), changed: true, arrivedThreadIDs: [])
            }
            let records = json["history"]?.arrayValue ?? []
            changed = changed || !records.isEmpty
            for record in records {
                for added in record["messagesAdded"]?.arrayValue ?? [] {
                    let labels = Set(added["message"]?["labelIds"]?.arrayValue?.compactMap(\.stringValue) ?? [])
                    guard let thread = added["message"]?["threadId"]?.stringValue,
                          labels.isSuperset(of: ["INBOX", "UNREAD"]), labels.isDisjoint(with: Self.notAnnounced),
                          !arrived.contains(thread) else { continue }
                    arrived.append(thread)
                }
            }
            if let historyID = json["historyId"]?.stringValue { next = historyID }
            pageToken = json["nextPageToken"]?.stringValue
        } while pageToken != nil
        return MailChanges(cursor: next, changed: changed, arrivedThreadIDs: arrived)
    }

    static let notAnnounced: Set<String> = ["SENT", "DRAFT", "SPAM", "TRASH", "CATEGORY_PROMOTIONS", "CATEGORY_SOCIAL",
                                            "CATEGORY_UPDATES", "CATEGORY_FORUMS"]

    func webURL(_ threadID: String) -> URL? {
        var components = URLComponents(string: "https://mail.google.com/mail/")
        components?.queryItems = [URLQueryItem(name: "authuser", value: account.address)]
        components?.fragment = "all/\(threadID)"
        return components?.url
    }

    private func list(_ query: [URLQueryItem], pageToken: String?) async throws -> MailPage {
        var items = query + [URLQueryItem(name: "maxResults", value: String(Self.pageSize))]
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        let json = try await api.get("users/me/threads", items)
        let ids = (json["threads"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
        var summaries: [Int: MailThreadSummary] = [:]
        for start in stride(from: 0, to: ids.count, by: Self.parallelReads) {
            let batch = Array(ids[start..<min(start + Self.parallelReads, ids.count)].enumerated())
            try await withThrowingTaskGroup(of: (Int, MailThreadSummary?).self) { group in
                for (offset, id) in batch {
                    group.addTask { (start + offset, try await headers(id)) }
                }
                for try await (index, summary) in group { summaries[index] = summary }
            }
        }
        return MailPage(threads: ids.indices.compactMap { summaries[$0] ?? nil },
                        nextPageToken: json["nextPageToken"]?.stringValue)
    }

    private func headers(_ threadID: String) async throws -> MailThreadSummary? {
        let json = try await api.get("users/me/threads/\(try GmailAPI.segment(threadID))", [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "To"),
            URLQueryItem(name: "metadataHeaders", value: "Subject"),
        ])
        return Self.summary(threadID: threadID, messages: (json["messages"]?.arrayValue ?? []).map(GmailMessage.init(json:)),
                            account: account)
    }

    static func summary(threadID: String, messages: [GmailMessage], account: MailAccount) -> MailThreadSummary? {
        guard !messages.isEmpty else { return nil }
        let sent = messages.filter { !$0.labelIds.contains("DRAFT") }
        let newest = sent.last ?? messages[messages.count - 1]
        var senders: [MailAddress] = []
        for message in sent.reversed() {
            for sender in message.addresses("From") where !senders.contains(where: {
                $0.address.caseInsensitiveCompare(sender.address) == .orderedSame
            }) {
                senders.append(sender)
            }
        }
        var recipients: [MailAddress] = []
        for message in sent.reversed() {
            for recipient in message.addresses("To") where !recipients.contains(where: {
                $0.address.caseInsensitiveCompare(recipient.address) == .orderedSame
            }) {
                recipients.append(recipient)
            }
        }
        let labels = Set(messages.flatMap(\.labelIds))
        return MailThreadSummary(
            id: MailThreadKey(accountID: account.id, threadID: threadID),
            subject: messages.lazy.compactMap { $0.subject }.first ?? "",
            senders: senders,
            snippet: newest.snippet ?? "",
            date: newest.internalDate ?? .distantPast,
            messageCount: max(sent.count, 1),
            isUnread: labels.contains("UNREAD"),
            isStarred: labels.contains("STARRED"),
            hasAttachments: messages.contains { $0.json["payload"]?["mimeType"]?.stringValue?.lowercased() == "multipart/mixed" },
            hasDraft: labels.contains("DRAFT"),
            folderIDs: labels.filter(GmailMovePlan.isFolder).sorted(),
            recipients: recipients.isEmpty ? nil : recipients)
    }

    static func message(_ message: GmailMessage) -> MailMessage? {
        guard let id = message.id else { return nil }
        let parts = GmailMessage.parts(message.json["payload"])
        let text = GmailText.bodyText(plain: parts.plain, html: parts.html) ?? ""
        return MailMessage(
            id: id,
            from: message.addresses("From").first ?? MailAddress(address: ""),
            to: message.addresses("To"),
            cc: message.addresses("Cc"),
            bcc: message.addresses("Bcc"),
            date: message.internalDate ?? .distantPast,
            subject: message.subject ?? "",
            snippet: message.snippet ?? "",
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            html: parts.html,
            attachments: parts.attachments.map(\.file),
            isDraft: message.labelIds.contains("DRAFT"),
            isUnread: message.labelIds.contains("UNREAD"),
            messageID: message.header("Message-ID"),
            references: message.header("References"),
            replyTo: message.addresses("Reply-To"),
            unsubscribe: MailUnsubscribe(header: message.header))
    }
}

extension GmailMailTransport {
    static func integer(_ value: ToolJSON?) -> Int? {
        switch value {
        case .integer(let number)?: Int(exactly: number)
        case .number(let number)?: Int(exactly: number.rounded())
        case .string(let text)?: Int(text)
        default: nil
        }
    }
}

