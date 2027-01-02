import Foundation
import YardletAgentTools
import YardletRemote

struct OutlookMailTransport: MailAccountTransport {
    let api: GraphAPI
    let account: MailAccount
    static let pageSize = 50

    static let listFields = "id,conversationId,subject,from,toRecipients,receivedDateTime,isRead,flag,hasAttachments,"
        + "bodyPreview,isDraft,webLink,inferenceClassification,parentFolderId"

    static let wellKnown: [(name: String, role: MailFolderRole)] = [
        ("inbox", .inbox), ("sentitems", .sent), ("drafts", .drafts), ("archive", .archive),
        ("junkemail", .spam), ("deleteditems", .trash),
    ]

    func inbox(pageToken: String?) async throws -> MailPage {
        try await page(["me", "mailFolders", "inbox", "messages"], pageToken: pageToken)
    }

    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage {
        try await page(["me", "mailFolders", try GraphAPI.segment(folder.id), "messages"], pageToken: pageToken)
    }

    func search(_ query: String, pageToken: String?) async throws -> MailPage {
        let json: ToolJSON
        if let pageToken {
            json = try await api.get(page: pageToken)
        } else {
            let quoted = "\"" + query.replacingOccurrences(of: "\"", with: "") + "\""
            json = try await api.get(["me", "messages"], [URLQueryItem(name: "$search", value: quoted),
                                                          URLQueryItem(name: "$top", value: String(Self.pageSize)),
                                                          URLQueryItem(name: "$select", value: Self.listFields)])
        }
        return MailPage(threads: Self.threads(json["value"]?.arrayValue ?? [], account: account),
                        nextPageToken: json["@odata.nextLink"]?.stringValue)
    }

    func page(_ path: [String], pageToken: String?, filter: String? = nil) async throws -> MailPage {
        var query = [URLQueryItem(name: "$top", value: String(Self.pageSize)), URLQueryItem(name: "$select", value: Self.listFields)]
        if let filter {
            query += [URLQueryItem(name: "$filter", value: filter),
                      URLQueryItem(name: "$orderby", value: "inferenceClassification,receivedDateTime desc")]
        } else {
            query.append(URLQueryItem(name: "$orderby", value: "receivedDateTime desc"))
        }
        let json = if let pageToken { try await api.get(page: pageToken) } else { try await api.get(path, query) }
        return MailPage(threads: Self.threads(json["value"]?.arrayValue ?? [], account: account),
                        nextPageToken: json["@odata.nextLink"]?.stringValue)
    }

    static func threads(_ messages: [ToolJSON], account: MailAccount) -> [MailThreadSummary] {
        var order: [String] = []
        var byConversation: [String: [ToolJSON]] = [:]
        for message in messages {
            guard let conversation = message["conversationId"]?.stringValue ?? message["id"]?.stringValue else { continue }
            if byConversation[conversation] == nil { order.append(conversation) }
            byConversation[conversation, default: []].append(message)
        }
        return order.compactMap { conversation in
            summary(conversation: conversation, messages: byConversation[conversation] ?? [], account: account)
        }
    }

    static func summary(conversation: String, messages: [ToolJSON], account: MailAccount) -> MailThreadSummary? {
        let sent = messages.filter { $0["isDraft"] != .bool(true) }
        guard let newest = sent.first ?? messages.first else { return nil }
        var senders: [MailAddress] = []
        for message in sent {
            if let sender = person(message["from"]), !senders.contains(where: {
                $0.address.caseInsensitiveCompare(sender.address) == .orderedSame
            }) { senders.append(sender) }
        }
        var recipients: [MailAddress] = []
        for message in sent {
            for recipient in people(message["toRecipients"]) where !recipients.contains(where: {
                $0.address.caseInsensitiveCompare(recipient.address) == .orderedSame
            }) { recipients.append(recipient) }
        }
        let places = Set(messages.compactMap { $0["parentFolderId"]?.stringValue })
        return MailThreadSummary(
            id: MailThreadKey(accountID: account.id, threadID: conversation),
            subject: (messages.last ?? newest)["subject"]?.stringValue ?? "",
            senders: senders,
            snippet: newest["bodyPreview"]?.stringValue ?? "",
            date: date(newest["receivedDateTime"]) ?? .distantPast,
            messageCount: max(sent.count, 1),
            isUnread: sent.contains { $0["isRead"] == .bool(false) },
            isStarred: messages.contains { $0["flag"]?["flagStatus"]?.stringValue == "flagged" },
            hasAttachments: messages.contains { $0["hasAttachments"] == .bool(true) },
            hasDraft: messages.contains { $0["isDraft"] == .bool(true) },
            folderIDs: places.isEmpty ? nil : places.sorted(),
            recipients: recipients.isEmpty ? nil : recipients)
    }

    func thread(_ threadID: String) async throws -> MailThread {
        let messages = try await conversation(threadID, fields: Self.listFields + ",ccRecipients,bccRecipients,replyTo,"
            + "internetMessageId,internetMessageHeaders,createdDateTime,body", html: true)
        guard let summary = Self.summary(conversation: threadID, messages: Array(messages.reversed()), account: account) else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This message could not be read"))
        }
        let read = messages.compactMap(Self.message)
        let files = try await withThrowingTaskGroup(of: (String, [ToolJSON]).self) { group in
            for message in read {
                if message.hasFiles {
                    group.addTask { (message.id, try await files(of: message.id)) }
                } else if !MailPictures.names(in: message.message.html).isEmpty {
                    group.addTask { (message.id, (try? await files(of: message.id)) ?? []) }
                }
            }
            var found: [String: [ToolJSON]] = [:]
            for try await (id, files) in group { found[id] = files }
            return found
        }
        let webLink = messages.last { $0["isDraft"] != .bool(true) }?["webLink"]?.stringValue
        return MailThread(summary: summary,
                          messages: try await withFiles(files, read.map(\.message)),
                          webURL: webLink.flatMap(URL.init(string:)))
    }

    private func withFiles(_ files: [String: [ToolJSON]], _ messages: [MailMessage]) async throws -> [MailMessage] {
        var messages = messages
        var inline: [MailPictures.File<String>] = []
        for (index, message) in messages.enumerated() where !MailPictures.names(in: message.html).isEmpty {
            inline += (files[message.id] ?? []).filter {
                $0["isInline"] == .bool(true) && $0["contentType"]?.stringValue?.lowercased().hasPrefix("image/") == true
            }.compactMap { file in
                file["id"]?.stringValue.map { .init(message: index, size: Self.integer(file["size"]) ?? 0, content: $0) }
            }
        }
        let ids = messages.map(\.id)
        let pictures = try await MailPictures.load(inline) { [api] file in
            let json = try await api.get(["me", "messages", try GraphAPI.segment(ids[file.message]), "attachments",
                                          try GraphAPI.segment(file.content)], maximumBytes: MailPictures.pictureLimit * 3 / 2)
            guard let name = json["contentId"]?.stringValue, let text = json["contentBytes"]?.stringValue,
                  let data = Data(base64Encoded: text) else { throw GraphAPI.Failure.unreadableAnswer }
            return (file: file, name: MailPictures.name(name), data: data)
        }
        for index in messages.indices {
            let names = MailPictures.names(in: messages[index].html)
            let shown = pictures.filter { $0.file.message == index && names.contains($0.name) && MailPictures.isShown($0.data) }
            let named = Dictionary(shown.map { ($0.name, $0.data) }, uniquingKeysWith: { first, _ in first })
            let placed = MailPictures.placing(named, in: messages[index].html)
            messages[index].html = placed.html
            messages[index].attachments = Self.attachments(files[messages[index].id] ?? [], listsInline: !messages[index].isDraft,
                                                           without: Set(shown.filter { placed.names.contains($0.name) }.map(\.file.content)))
        }
        return messages
    }

    func conversation(_ id: String, fields: String, html: Bool = false) async throws -> [ToolJSON] {
        let quoted = id.replacingOccurrences(of: "'", with: "''")
        var json = try await api.get(["me", "messages"], [URLQueryItem(name: "$filter", value: "conversationId eq '\(quoted)'"),
                                                          URLQueryItem(name: "$top", value: "100"),
                                                          URLQueryItem(name: "$select", value: fields)],
                                     headers: html ? ["Prefer": "outlook.body-content-type=\"html\""] : [:])
        var messages = json["value"]?.arrayValue ?? []
        while let next = json["@odata.nextLink"]?.stringValue, messages.count < 500 {
            json = try await api.get(page: next, headers: html ? ["Prefer": "outlook.body-content-type=\"html\""] : [:])
            messages += json["value"]?.arrayValue ?? []
        }
        return messages.sorted { (Self.date($0["receivedDateTime"]) ?? .distantPast) < (Self.date($1["receivedDateTime"]) ?? .distantPast) }
    }

    static func downloadAttachment(_ id: String, message messageID: String, api: GraphAPI, taskID: UUID) async throws -> ToolJSON {
        let path = ["me", "messages", try GraphAPI.segment(messageID), "attachments", try GraphAPI.segment(id)]
        let metadata = try await api.get(path, [URLQueryItem(name: "$select", value: "id,name,contentType,size")],
                                         maximumBytes: 64 * 1024)
        guard metadata["id"] == .string(id), let filename = metadata["name"]?.stringValue,
              let size = integer(metadata["size"]), size >= 0 else { throw GraphAPI.Failure.unreadableAnswer }
        guard metadata["@odata.type"] != .string("#microsoft.graph.referenceAttachment") else {
            throw ConnectorToolArguments.Problem.invalid("This attachment is a link to a file.")
        }
        let limit = MailAttachmentDownload.maximumBytes
        guard size <= limit else { throw GraphAPI.Failure.tooLarge(bytes: size, limit: limit) }
        let data = try await api.bytes(path + ["$value"], maximumBytes: limit)
        return try MailAttachmentDownload.save(data, filename: filename,
                                               mimeType: metadata["contentType"]?.stringValue ?? "application/octet-stream",
                                               taskID: taskID)
    }

    var readsAttachments: Bool { true }

    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        guard file.size <= limit else { throw ConnectorResponseLimit(maximumBytes: limit) }
        let path = ["me", "messages", try GraphAPI.segment(messageID), "attachments", try GraphAPI.segment(file.id), "$value"]
        let size = Double(max(1, file.size))
        return try await api.bytes(path, maximumBytes: limit, progress: { progress(min(1, Double($0) / size)) })
    }

    private func files(of messageID: String) async throws -> [ToolJSON] {
        try await listing(of: messageID, fields: "id,name,size,contentType,isInline")
    }

    private func heldFiles(of messageID: String) async throws -> [MailAttachment] {
        let files = try await listing(of: messageID, fields: "id,name,size,contentType,isInline,lastModifiedDateTime")
        return Self.attachments(files.map { ($0, Self.date($0["lastModifiedDateTime"]) ?? .distantPast) }.sorted { $0.1 < $1.1 }.map(\.0))
    }

    private func listing(of messageID: String, fields: String) async throws -> [ToolJSON] {
        var json = try await api.get(["me", "messages", try GraphAPI.segment(messageID), "attachments"],
                                     [URLQueryItem(name: "$select", value: fields)])
        var files = json["value"]?.arrayValue ?? []
        while let next = json["@odata.nextLink"]?.stringValue, files.count < 500 {
            json = try await api.get(page: next)
            files += json["value"]?.arrayValue ?? []
        }
        return files
    }

    static func attachments(_ files: [ToolJSON], listsInline: Bool = false, without shown: Set<String> = []) -> [MailAttachment] {
        files.compactMap { file in
            guard listsInline || file["isInline"] != .bool(true), let id = file["id"]?.stringValue, !shown.contains(id)
            else { return nil }
            return MailAttachment(id: id, name: file["name"]?.stringValue ?? "", size: integer(file["size"]) ?? 0,
                                  mimeType: file["contentType"]?.stringValue
                                    ?? (file["@odata.type"] == .string("#microsoft.graph.itemAttachment") ? "message/rfc822"
                                        : "application/octet-stream"))
        }
    }

    static func message(_ json: ToolJSON) -> (message: MailMessage, hasFiles: Bool, id: String)? {
        guard let id = json["id"]?.stringValue else { return nil }
        let html = json["body"]?["contentType"]?.stringValue?.lowercased() == "html" ? json["body"]?["content"]?.stringValue : nil
        let text = html.map(GmailText.plainText(fromHTML:)) ?? json["body"]?["content"]?.stringValue ?? ""
        let isDraft = json["isDraft"] == .bool(true)
        let message = MailMessage(
            id: id,
            from: person(json["from"]) ?? MailAddress(address: ""),
            to: people(json["toRecipients"]), cc: people(json["ccRecipients"]), bcc: people(json["bccRecipients"]),
            date: date(json[isDraft ? "createdDateTime" : "receivedDateTime"]) ?? date(json["receivedDateTime"]) ?? .distantPast,
            subject: json["subject"]?.stringValue ?? "",
            snippet: json["bodyPreview"]?.stringValue ?? "",
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            html: html,
            attachments: [],
            isDraft: isDraft,
            isUnread: json["isRead"] == .bool(false),
            messageID: json["internetMessageId"]?.stringValue,
            replyTo: people(json["replyTo"]),
            unsubscribe: MailUnsubscribe(header: { name in
                json["internetMessageHeaders"]?.arrayValue?.first {
                    $0["name"]?.stringValue?.caseInsensitiveCompare(name) == .orderedSame
                }?["value"]?.stringValue
            }))
        return (message, json["hasAttachments"] == .bool(true), id)
    }

    func saveDraft(_ composition: MailComposition) async throws -> String {
        let sanitizedHTML = composition.htmlBody.map(MailRichText.sanitizeHTML).flatMap { $0.isEmpty ? nil : $0 }
        let bodyPayload: ToolJSON = if let sanitizedHTML {
            .object(["contentType": .string("HTML"), "content": .string(sanitizedHTML)])
        } else {
            .object(["contentType": .string("Text"), "content": .string(composition.body)])
        }
        let totalAttachmentBytes = Self.totalAttachmentBytes(of: composition)
        if totalAttachmentBytes > GmailAttachmentFiles.limit {
            throw GmailOutgoingMessage.Problem.attachmentsTooLarge(bytes: totalAttachmentBytes)
        }
        var fields: [String: ToolJSON] = [
            "subject": .string(composition.subject),
            "body": bodyPayload,
            "toRecipients": Self.recipients(composition.to),
            "ccRecipients": Self.recipients(composition.cc),
            "bccRecipients": Self.recipients(composition.bcc),
        ]
        var held = composition.draftID
        if let id = held {
            do {
                _ = try await api.patch(["me", "messages", try GraphAPI.segment(id)], .object(fields))
            } catch GraphAPI.Failure.http(status: 404, message: _) where !composition.keepsDraftFiles {
                held = nil
            }
        }
        let isNew = held == nil
        let draftID: String
        if let held {
            draftID = held
        } else if composition.kind != .new, let answered = composition.replyToMessageID {
            let action = switch composition.kind {
            case .replyAll: "createReplyAll"
            case .forward: "createForward"
            default: "createReply"
            }
            let created = try await api.post(["me", "messages", try GraphAPI.segment(answered), action], .object([:]))
            guard let id = created["id"]?.stringValue else { throw GraphAPI.Failure.unreadableAnswer }
            draftID = id
            try await finishing(draftID) { [fields] in
                _ = try await api.patch(["me", "messages", try GraphAPI.segment(id)], .object(fields))
            }
        } else {
            fields["isDraft"] = .bool(true)
            let created = try await api.post(["me", "messages"], .object(fields))
            guard let id = created["id"]?.stringValue else { throw GraphAPI.Failure.unreadableAnswer }
            draftID = id
        }
        let existingFiles = isNew ? [] : try await listing(of: draftID, fields: "id,name,size,contentType,isInline,contentId,lastModifiedDateTime")
        let heldAttachments = Self.attachments(
            existingFiles.map { ($0, Self.date($0["lastModifiedDateTime"]) ?? .distantPast) }.sorted { $0.1 < $1.1 }.map(\.0))
        let changes = Self.fileChanges(composition, held: heldAttachments)
        for id in changes.remove {
            try await api.delete(["me", "messages", try GraphAPI.segment(draftID), "attachments", try GraphAPI.segment(id)])
        }
        let existingInlineFiles = existingFiles.filter { $0["isInline"] == .bool(true) }
        let wantedInlineCIDs = Set(composition.inlineImages.map { MailPictures.name($0.contentID) })
        let existingInlineCIDs = Set(existingInlineFiles.compactMap { $0["contentId"]?.stringValue.map(MailPictures.name) })
        if !composition.carriesFiles {
            for item in existingInlineFiles {
                guard let id = item["id"]?.stringValue else { continue }
                let cid = item["contentId"]?.stringValue.map(MailPictures.name)
                if let cid, !wantedInlineCIDs.contains(cid) {
                    try await api.delete(["me", "messages", try GraphAPI.segment(draftID), "attachments", try GraphAPI.segment(id)])
                }
            }
        }
        let addedInline = composition.inlineImages.filter { !existingInlineCIDs.contains(MailPictures.name($0.contentID)) }
        guard isNew else {
            try await Self.attach(changes.add, to: draftID, api: api)
            try await Self.attachInline(addedInline, to: draftID, api: api)
            return draftID
        }
        try await finishing(draftID) {
            try await Self.attach(changes.add, to: draftID, api: api)
            try await Self.attachInline(addedInline, to: draftID, api: api)
        }
        return draftID
    }

    private func finishing(_ newDraft: String, _ step: () async throws -> Void) async throws {
        do {
            try await step()
        } catch {
            _ = await Task { try? await discardDraft(newDraft) }.value
            throw error
        }
    }

    static func fileChanges(_ composition: MailComposition, held: [MailAttachment]) -> (remove: [String], add: [URL]) {
        func name(_ url: URL) -> String { GmailAttachmentFiles.displayName(url.path(percentEncoded: false)) }
        guard var originals = composition.originalFiles ?? (composition.carriesFiles ? nil : []) else {
            let present = Set(held.map(\.name))
            return ([], composition.attachments.filter { !present.contains(name($0)) })
        }
        let ours = Dictionary(grouping: held.filter { file in
            guard let index = originals.firstIndex(of: file.name) else { return true }
            originals.remove(at: index)
            return false
        }, by: \.name)
        let shown = Dictionary(grouping: composition.attachments, by: name)
        let kept = Set(shown.filter { name, urls in
            ours[name]?.count == urls.count && urls.allSatisfy { composition.savedFiles?.contains($0) ?? true }
        }.keys)
        return (ours.filter { !kept.contains($0.key) }.values.flatMap { $0.map(\.id) },
                composition.attachments.filter { !kept.contains(name($0)) })
    }

    static let attachmentLimit = 3 * 1024 * 1024
    static let uploadRange = 10 * 320 * 1024

    static func totalAttachmentBytes(of composition: MailComposition) -> Int {
        var total = 0
        for url in composition.attachments + composition.inlineImages.map(\.fileURL) {
            guard let file = try? FileHandle.reading(url) else { continue }
            defer { try? file.close() }
            if let size = try? file.seekToEnd() {
                total += Int(size)
            }
        }
        return total
    }

    static func attach(_ files: [URL], to messageID: String, api: GraphAPI) async throws {
        let attachments = ["me", "messages", try GraphAPI.segment(messageID), "attachments"]
        for url in files {
            let name = GmailAttachmentFiles.displayName(url.path)
            let type = FileTypes.mimeType(forExtension: url.pathExtension) ?? "application/octet-stream"
            try await uploadFile(url: url, name: name, mimeType: type, isInline: false, contentID: nil,
                                 attachmentsPath: attachments, api: api)
        }
    }

    static func attachInline(_ images: [MailInlineImage], to messageID: String, api: GraphAPI) async throws {
        guard !images.isEmpty else { return }
        let attachments = ["me", "messages", try GraphAPI.segment(messageID), "attachments"]
        for image in images {
            let name = MailRichText.sanitizedFilename(image.filename)
            let type = MailRichText.sanitizedMIMEType(image.mimeType)
            let cid = MailRichText.sanitizedContentID(image.contentID)
            try await uploadFile(url: image.fileURL, name: name, mimeType: type, isInline: true, contentID: cid,
                                 attachmentsPath: attachments, api: api)
        }
    }

    private static func uploadFile(url: URL, name: String, mimeType: String, isInline: Bool, contentID: String?,
                                   attachmentsPath: [String], api: GraphAPI) async throws {
        let file = try FileHandle.reading(url)
        defer { try? file.close() }
        let size = Int(try file.seekToEnd())
        try file.seek(toOffset: 0)
        if size < attachmentLimit {
            var payload: [String: ToolJSON] = [
                "@odata.type": .string("#microsoft.graph.fileAttachment"),
                "name": .string(name),
                "contentType": .string(mimeType),
                "contentBytes": .string((try file.readToEnd() ?? Data()).base64EncodedString()),
            ]
            if isInline {
                payload["isInline"] = .bool(true)
                if let contentID { payload["contentId"] = .string(contentID) }
            }
            _ = try await api.post(attachmentsPath, .object(payload))
            return
        }
        var item: [String: ToolJSON] = [
            "attachmentType": .string("file"),
            "name": .string(name),
            "size": .integer(Int64(size)),
            "contentType": .string(mimeType),
        ]
        if isInline {
            item["isInline"] = .bool(true)
            if let contentID { item["contentId"] = .string(contentID) }
        }
        let session = try await api.post(attachmentsPath + ["createUploadSession"], .object(["AttachmentItem": .object(item)]))
        guard let link = session["uploadUrl"]?.stringValue, let upload = URL(string: link), upload.scheme == "https" else {
            throw GraphAPI.Failure.unreadableAnswer
        }
        do {
            var offset = 0
            while offset < size {
                guard let range = try file.read(upToCount: min(uploadRange, size - offset)), !range.isEmpty else {
                    throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url])
                }
                _ = try await api.upload(range, at: offset, of: size, to: upload)
                offset += range.count
            }
        } catch {
            await api.cancelUpload(upload)
            throw error
        }
    }

    func sendDraft(_ draftID: String) async throws -> MailSentDraft {
        do {
            _ = try await api.post(["me", "messages", try GraphAPI.segment(draftID), "send"], .object([:]))
        } catch GraphAPI.Failure.http(status: 404, message: _) {
            throw MailFailure.gone
        }
        return MailSentDraft(draftKept: false)
    }

    func discardDraft(_ draftID: String) async throws {
        do {
            try await api.delete(["me", "messages", try GraphAPI.segment(draftID)])
        } catch GraphAPI.Failure.http(status: 404, message: _) {}
    }

    func draftID(forMessage messageID: String) async throws -> String { messageID }

    func changeCursor() async throws -> String {
        let since = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-86_400))
        var json = try await api.get(["me", "mailFolders", "inbox", "messages", "delta"],
                                     [URLQueryItem(name: "$select", value: "id,conversationId,isRead,isDraft,receivedDateTime,inferenceClassification"),
                                      URLQueryItem(name: "$filter", value: "receivedDateTime ge \(since)")])
        while let next = json["@odata.nextLink"]?.stringValue { json = try await api.get(page: next) }
        guard let link = json["@odata.deltaLink"]?.stringValue else { throw GraphAPI.Failure.unreadableAnswer }
        return Self.cursor(link, at: .now)
    }

    func changes(since cursor: String) async throws -> MailChanges {
        guard let (link, taken) = Self.parse(cursor) else {
            return MailChanges(cursor: try await changeCursor(), changed: true, arrivedThreadIDs: [])
        }
        var json: ToolJSON
        do {
            json = try await api.get(page: link, headers: ["Prefer": "odata.maxpagesize=100"])
        } catch GraphAPI.Failure.http(status: 410, _) {
            return MailChanges(cursor: try await changeCursor(), changed: true, arrivedThreadIDs: [])
        }
        var items = json["value"]?.arrayValue ?? []
        while let next = json["@odata.nextLink"]?.stringValue {
            json = try await api.get(page: next)
            items += json["value"]?.arrayValue ?? []
        }
        guard let deltaLink = json["@odata.deltaLink"]?.stringValue else { throw GraphAPI.Failure.unreadableAnswer }
        var arrived: [String] = []
        for item in items where item["@removed"] == nil {
            guard item["isRead"] == .bool(false), item["isDraft"] != .bool(true),
                  item["inferenceClassification"]?.stringValue != "other",
                  let received = Self.date(item["receivedDateTime"]), received > taken,
                  let conversation = item["conversationId"]?.stringValue, !arrived.contains(conversation) else { continue }
            arrived.append(conversation)
        }
        return MailChanges(cursor: Self.cursor(deltaLink, at: .now), changed: !items.isEmpty, arrivedThreadIDs: arrived)
    }

    static func cursor(_ link: String, at date: Date) -> String {
        "\(Int(date.timeIntervalSince1970))|\(link)"
    }

    static func parse(_ cursor: String) -> (link: String, taken: Date)? {
        guard let bar = cursor.firstIndex(of: "|"), let seconds = Double(cursor[..<bar]) else { return nil }
        return (String(cursor[cursor.index(after: bar)...]), Date(timeIntervalSince1970: seconds))
    }

    static func person(_ recipient: ToolJSON?) -> MailAddress? {
        guard let address = recipient?["emailAddress"]?["address"]?.stringValue, !address.isEmpty else { return nil }
        return MailAddress(name: recipient?["emailAddress"]?["name"]?.stringValue, address: address)
    }

    static func people(_ recipients: ToolJSON?) -> [MailAddress] {
        (recipients?.arrayValue ?? []).compactMap(person)
    }

    static func recipients(_ field: String) -> ToolJSON {
        .array(MailAddressList.parse(MailAddressList.joined(field)).map { address in
            var email: [String: ToolJSON] = ["address": .string(address.address)]
            if let name = address.name { email["name"] = .string(name) }
            return .object(["emailAddress": .object(email)])
        })
    }

    static func date(_ value: ToolJSON?) -> Date? {
        guard let text = value?.stringValue else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    static func integer(_ value: ToolJSON?) -> Int? {
        switch value {
        case .integer(let number)?: Int(exactly: number)
        case .number(let number)?: Int(exactly: number.rounded())
        default: nil
        }
    }
}
