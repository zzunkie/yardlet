import Foundation
import YardletRemote

struct IMAPMailTransport: MailAccountTransport {
    let session: IMAPMailSession
    let account: MailAccount

    func folders() async throws -> [MailFolder] { try await session.folders() }
    func inbox(pageToken: String?) async throws -> MailPage { try await session.inbox(pageToken: pageToken) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage {
        try await session.list(folder.id, pageToken: pageToken)
    }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { try await session.search(query) }
    func search(_ query: String, in folder: MailFolder) async throws -> MailPage { try await session.search(query, in: folder.id) }
    func thread(_ threadID: String) async throws -> MailThread { try await session.thread(threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {
        if let failure = await session.change([threadID], change).failed[threadID] { throw failure }
    }
    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult {
        await session.change(threadIDs, change)
    }
    var abilities: MailAbilities {
        let gmail = session.isGmailHost
        return MailAbilities(movesThreads: true, managesFolders: true, canEmptyFolder: true, supportsPromotionsSplit: gmail,
                             searchesByConditions: true, folderDeletion: gmail ? .keepsMessages : .deletesMessages)
    }
    func inbox(_ part: MailInboxPart, pageToken: String?) async throws -> MailPage {
        try await session.inbox(part, pageToken: pageToken)
    }
    func find(_ query: MailSearchQuery, pageToken: String?) async throws -> MailPage { try await session.find(query) }
    func createFolder(_ name: String, under parentID: String?) async throws -> String {
        try await session.createFolder(name, under: parentID)
    }
    func renameFolder(_ folderID: String, to name: String) async throws { try await session.renameFolder(folderID, to: name) }
    func deleteFolder(_ folderID: String) async throws { try await session.deleteFolder(folderID) }
    func messageCount(in folderID: String) async throws -> Int { try await session.messageCount(in: folderID) }
    func emptyFolder(_ folderID: String) async throws -> MailEmptyResult { try await session.emptyFolder(folderID) }
    func saveDraft(_ composition: MailComposition) async throws -> String { try await session.saveDraft(composition) }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { try await session.sendDraft(draftID) }
    func discardDraft(_ draftID: String) async throws { try await session.discardDraft(draftID) }
    func draftID(forMessage messageID: String) async throws -> String {
        _ = try IMAPMessageRef.parse(messageID)
        return messageID
    }
    func changeCursor() async throws -> String { try await session.changeCursor() }
    func changes(since cursor: String) async throws -> MailChanges { try await session.changes(since: cursor) }
    var readsAttachments: Bool { true }
    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        try await session.attachment(file.id, in: messageID, limit: limit, progress: progress,
                                     tooLarge: ConnectorResponseLimit(maximumBytes: limit)).data
    }
}

struct IMAPMessageRef: Hashable, Sendable {
    var validity: UInt32
    var uid: UInt32
    var folder: String

    var id: String { "\(validity):\(uid):\(folder)" }

    static func parse(_ id: String) throws -> IMAPMessageRef {
        let parts = id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let validity = UInt32(parts[0]), let uid = UInt32(parts[1]), uid > 0,
              !parts[2].isEmpty, parts[2].rangeOfCharacter(from: .controlCharacters) == nil else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This message could not be read"))
        }
        return IMAPMessageRef(validity: validity, uid: uid, folder: String(parts[2]))
    }
}

actor IMAPMailSession {
    nonisolated let id: UUID
    nonisolated let address: String
    nonisolated let settings: MailServerSettings
    private let credentials: any ConnectorCredentialStoring
    private let sockets: any MailSocketOpening
    private let refused: @Sendable () async -> Void
    private let now: @Sendable () -> Date

    private var client: IMAPClient?
    var selected: String?
    private var lastUsed = Date.distantPast
    var mailboxes: [IMAPMailbox]?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    static let pageSize = 50
    static let wholeMessageLimit = 4 * 1024 * 1024
    static let idleCheck: TimeInterval = 120
    static let recentCount = 20

    static let listItems = "UID FLAGS INTERNALDATE RFC822.SIZE ENVELOPE BODYSTRUCTURE BODY.PEEK[TEXT]<0.2048>"

    init(id: UUID, address: String, settings: MailServerSettings, credentials: any ConnectorCredentialStoring,
         sockets: any MailSocketOpening, refused: @escaping @Sendable () async -> Void = {},
         now: @escaping @Sendable () -> Date = Date.init) {
        self.id = id
        self.address = address
        self.settings = settings
        self.credentials = credentials
        self.sockets = sockets
        self.refused = refused
        self.now = now
    }

    nonisolated static func address(_ settings: MailServerSettings) -> URL {
        var components = URLComponents()
        components.scheme = "imaps"
        components.host = settings.imapHost
        components.port = settings.imapPort
        return components.url ?? LocalConnectorService.imapMail.address
    }

    static func verify(_ settings: MailServerSettings, password: String, sockets: any MailSocketOpening) async throws {
        let imap = IMAPClient(opener: sockets, host: settings.imapHost, port: settings.imapPort, security: settings.imapSecurity,
                              username: settings.imapUsername, password: password)
        do { try await imap.connect() } catch { throw checkFailure(error) }
        await imap.logout()
        do { try await smtp(settings, password: password, sockets: sockets).check() } catch { throw checkFailure(error) }
    }

    func check() async throws {
        try await run { _ in }
    }

    func close() async {
        let client = client
        self.client = nil
        selected = nil
        await client?.logout()
    }

    func folders() async throws -> [MailFolder] {
        try await run { client in
            let boxes = try await self.mailboxList(client, fresh: true)
            let roles = Self.roles(boxes)
            var folders: [MailFolder] = []
            for box in boxes where box.isSelectable && !box.attributes.contains("\\all") {
                let role = roles[box.rawName] ?? .label
                let path = Self.path(box)
                var folder = MailFolder(id: box.rawName, name: role == .inbox ? L10n.string("Mail inbox") : path.last ?? box.name,
                                        role: role, depth: role == .label ? max(0, path.count - 1) : 0)
                if [.inbox, .spam, .drafts].contains(role), let status = try? await client.status(box.rawName) {
                    folder.unreadCount = role == .drafts ? status.messages : status.unseen
                }
                folders.append(folder)
            }
            let labelOrder = Dictionary(boxes.map { ($0.rawName, Self.path($0).joined(separator: "\u{0}")) }) { first, _ in first }
            return folders.sorted { lhs, rhs in
                guard lhs.role == rhs.role else { return lhs.role < rhs.role }
                return (labelOrder[lhs.id] ?? lhs.name).localizedStandardCompare(labelOrder[rhs.id] ?? rhs.name) == .orderedAscending
            }
        }
    }

    static func roles(_ boxes: [IMAPMailbox]) -> [String: MailFolderRole] {
        var roles: [String: MailFolderRole] = [:]
        var taken: Set<MailFolderRole> = []
        func assign(_ box: IMAPMailbox, _ role: MailFolderRole?) {
            guard let role, roles[box.rawName] == nil, !taken.contains(role) else { return }
            roles[box.rawName] = role
            taken.insert(role)
        }
        let selectable = boxes.filter(\.isSelectable)
        for box in selectable where box.rawName.caseInsensitiveCompare("INBOX") == .orderedSame { assign(box, .inbox) }
        for box in selectable { assign(box, specialUse(box.attributes)) }
        for box in selectable where Self.path(box).count == 1 { assign(box, namedRoles[box.name.lowercased()]) }
        return roles
    }

    private static func specialUse(_ attributes: Set<String>) -> MailFolderRole? {
        if attributes.contains("\\sent") { return .sent }
        if attributes.contains("\\drafts") { return .drafts }
        if attributes.contains("\\junk") { return .spam }
        if attributes.contains("\\trash") { return .trash }
        if attributes.contains("\\archive") { return .archive }
        if attributes.contains("\\flagged") { return .starred }
        return nil
    }

    private static let namedRoles: [String: MailFolderRole] = {
        var roles: [String: MailFolderRole] = [:]
        for name in ["sent", "sent messages", "sent items", "sent mail", "보낸편지함", "보낸메일함", "보낸 편지함", "보낸 메일함"] {
            roles[name] = .sent
        }
        for name in ["drafts", "draft", "임시보관함", "임시 보관함", "임시저장함"] { roles[name] = .drafts }
        for name in ["spam", "junk", "junk email", "junk e-mail", "bulk mail", "스팸편지함", "스팸메일함", "스팸함", "스팸 편지함"] {
            roles[name] = .spam
        }
        for name in ["trash", "deleted items", "deleted messages", "bin", "휴지통"] { roles[name] = .trash }
        for name in ["archive", "archives", "보관함", "보관 메일함"] { roles[name] = .archive }
        return roles
    }()

    static func path(_ box: IMAPMailbox) -> [String] {
        guard let delimiter = box.delimiter, !delimiter.isEmpty else { return [box.name] }
        var levels = box.name.components(separatedBy: delimiter)
        if levels.count > 1, levels[0].caseInsensitiveCompare("INBOX") == .orderedSame { levels.removeFirst() }
        return levels
    }

    func mailboxList(_ client: IMAPClient, fresh: Bool = false) async throws -> [IMAPMailbox] {
        if !fresh, let mailboxes { return mailboxes }
        let boxes = try await client.list()
        mailboxes = boxes
        return boxes
    }

    func folder(_ client: IMAPClient, _ role: MailFolderRole) async throws -> String? {
        Self.roles(try await mailboxList(client)).first { $0.value == role }?.key
    }

    func inbox(pageToken: String?) async throws -> MailPage {
        try await list(nil, pageToken: pageToken)
    }

    func list(_ folderID: String?, pageToken: String?) async throws -> MailPage {
        try await run { client in try await self.page(client, folderID, pageToken: pageToken) }
    }

    func page(_ client: IMAPClient, _ folderID: String?, pageToken: String?) async throws -> MailPage {
        let raw = try await resolved(client, folderID)
        let selection = try await select(client, raw, fresh: pageToken == nil)
        guard let validity = selection.uidValidity else { throw IMAPFailure.unexpected("The folder has no UIDVALIDITY.") }
        var end = selection.exists
        if let pageToken {
            let parts = pageToken.split(separator: ":")
            if parts.count == 2, UInt32(parts[0]) == validity, let left = Int(parts[1]) { end = min(left, end) }
        }
        guard end > 0 else { return MailPage(threads: [], nextPageToken: nil) }
        let start = max(1, end - Self.pageSize + 1)
        let fetched = try await client.fetch(sequence: Array(UInt32(start)...UInt32(end)), items: Self.listItems)
        let threads = fetched.compactMap { summary($0, folder: raw, validity: validity) }.sorted { $0.date > $1.date }
        return MailPage(threads: threads, nextPageToken: start > 1 ? "\(validity):\(start - 1)" : nil)
    }

    func search(_ query: String, in folderID: String? = nil) async throws -> MailPage {
        try await run { client in
            let searched: [String]
            if let folderID {
                searched = [folderID]
            } else {
                let roles = Self.roles(try await self.mailboxList(client))
                searched = [MailFolderRole.inbox, .archive, .sent].compactMap { role in roles.first { $0.value == role }?.key }
            }
            let term = IMAPClient.quoted(query)
            var threads: [MailThreadSummary] = []
            var answers = false
            for raw in searched {
                let selection = try await self.select(client, raw, fresh: true)
                guard let validity = selection.uidValidity, selection.exists > 0 else { continue }
                var found: [UInt32]
                do { found = try await client.search("TEXT \(term)") } catch IMAPFailure.refused { found = [] }
                if found.isEmpty { found = try await client.search("OR SUBJECT \(term) FROM \(term)") }
                if found.isEmpty, !answers {
                    let last = UInt32(selection.exists)
                    guard try await client.search("\(last)") == [last] else { throw Self.noSearch }
                    answers = true
                }
                threads += try await client.fetch(sequence: Array(found.sorted().suffix(Self.pageSize)), items: Self.listItems)
                    .compactMap { self.summary($0, folder: raw, validity: validity) }
            }
            return MailPage(threads: Array(threads.sorted { $0.date > $1.date }.prefix(Self.pageSize)), nextPageToken: nil)
        }
    }

    nonisolated func summary(_ fetch: IMAPFetch, folder: String, validity: UInt32) -> MailThreadSummary? {
        let flags = Set(fetch.flags.map { $0.lowercased() })
        guard let uid = fetch.uid, !flags.contains("\\deleted") else { return nil }
        let envelope = fetch.envelope
        let structure = fetch.bodyStructure
        let snippet = fetch.sections["TEXT"].map { text in
            MIMESnippet.text(fromPartial: text, transferEncoding: structure?.isMultipart == false ? structure?.encoding : nil,
                             charset: structure?.charset,
                             contentType: structure.map { "\($0.type)/\($0.subtype)" },
                             boundary: structure?.parameters["boundary"])
        } ?? ""
        let ref = IMAPMessageRef(validity: validity, uid: uid, folder: folder)
        let recipients = ((envelope?.to ?? []) + (envelope?.cc ?? [])).map(Self.address)
        return MailThreadSummary(
            id: MailThreadKey(accountID: id, threadID: ref.id),
            subject: MIMEWords.decode(envelope?.subject ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            senders: (envelope?.from ?? []).prefix(1).map(Self.address),
            snippet: snippet,
            date: fetch.internalDate ?? .distantPast,
            messageCount: 1,
            isUnread: !flags.contains("\\seen"),
            isStarred: flags.contains("\\flagged"),
            hasAttachments: structure?.hasAttachments ?? false,
            hasDraft: flags.contains("\\draft"),
            folderIDs: [folder],
            recipients: recipients.isEmpty ? nil : recipients)
    }

    private static func address(_ address: IMAPAddress) -> MailAddress {
        MailAddress(name: address.name.map(MIMEWords.decode), address: address.address)
    }

    func thread(_ threadID: String) async throws -> MailThread {
        let ref = try IMAPMessageRef.parse(threadID)
        return try await run { client in
            let head = try await self.messageHead(client, ref)
            let flags = Set(head.flags.map { $0.lowercased() })
            let date = head.internalDate ?? .distantPast
            let message: MailMessage
            if (head.size ?? 0) <= Self.wholeMessageLimit {
                let part = try await self.wholeMessage(client, ref)
                message = Self.message(part, id: threadID, flags: flags, date: date)
            } else {
                message = try await self.largeMessage(client, ref, head: head, flags: flags, date: date)
            }
            let summary = MailThreadSummary(
                id: MailThreadKey(accountID: self.id, threadID: threadID), subject: message.subject, senders: [message.from],
                snippet: message.snippet, date: date, messageCount: 1, isUnread: message.isUnread,
                isStarred: flags.contains("\\flagged"), hasAttachments: !message.attachments.isEmpty, hasDraft: message.isDraft,
                folderIDs: [ref.folder])
            return MailThread(summary: summary, messages: [message], webURL: nil,
                              gmailThreadID: head.gmailThreadID.map { String($0, radix: 16) })
        }
    }

    private func messageHead(_ client: IMAPClient, _ ref: IMAPMessageRef) async throws -> IMAPFetch {
        try await open(client, ref)
        var items = "UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE"
        if await client.capabilities.contains("X-GM-EXT-1") { items += " X-GM-THRID" }
        guard let head = try await client.fetch(uids: [ref.uid], items: items, maximumResponseBytes: Self.wholeMessageLimit).first
        else { throw Self.gone }
        return head
    }

    private func wholeMessage(_ client: IMAPClient, _ ref: IMAPMessageRef) async throws -> MIMEPart {
        let fetched = try await client.fetch(uids: [ref.uid], items: "BODY.PEEK[]", maximumResponseBytes: Self.wholeMessageLimit + 65536)
        guard let raw = fetched.first?.sections[""] else { throw Self.gone }
        guard raw.count <= Self.wholeMessageLimit else {
            throw MailFailure(kind: .unavailable, message: L10n.string("The message exceeds the size reported by the server."))
        }
        return MIMEMessage.parse(raw)
    }

    func attachment(_ attachmentID: String, in messageID: String, limit: Int = MailAttachmentDownload.maximumBytes,
                    progress: (@Sendable (Double) -> Void)? = nil,
                    tooLarge: (any Error)? = nil) async throws -> (data: Data, filename: String, mimeType: String) {
        let ref = try IMAPMessageRef.parse(messageID)
        let missing = MailFailure(kind: .unavailable, message: L10n.string("No attachment with that ID on this message."))
        return try await run { client in
            let head = try await self.messageHead(client, ref)
            if (head.size ?? 0) <= Self.wholeMessageLimit {
                guard let index = Int(attachmentID), String(index) == attachmentID, index >= 0 else { throw missing }
                let files = try await self.wholeMessage(client, ref).attachments
                guard files.indices.contains(index) else { throw missing }
                let file = files[index]
                guard file.body.count <= limit else { throw tooLarge ?? MailFailure(kind: .unavailable, message: L10n.string("Attachment exceeds the download size limit.")) }
                progress?(1)
                return (file.body, file.filename ?? L10n.string("Attachment"), file.contentType)
            }

            guard let file = Self.files(head.bodyStructure).first(where: { $0.section == attachmentID }),
                  let size = file.size else { throw missing }
            let tooLarge = tooLarge ?? MailFailure(kind: .unavailable, message: L10n.string("Attachment exceeds the download size limit."))
            let wireLimit = Self.attachmentWireLimit(encoding: file.encoding, decodedLimit: limit)
            guard size <= wireLimit else { throw tooLarge }
            let reading: (@Sendable (Int) -> Void)? = progress.map { report in
                { @Sendable bytes in report(min(1, Double(bytes) / Double(max(1, size)))) }
            }
            let fetched: [IMAPFetch]
            do {
                fetched = try await client.fetch(uids: [ref.uid], items: "BODY.PEEK[\(file.section)]",
                                                 maximumResponseBytes: wireLimit + 65536, progress: reading)
            } catch let failure as IMAPFailure where failure == .responseTooLarge {
                self.drop()
                throw tooLarge
            }
            guard let encoded = fetched.first?.sections[file.section] else { throw missing }
            guard encoded.count <= wireLimit else { throw tooLarge }
            let bytes = MIMETransfer.decode(Array(encoded)[...], encoding: file.encoding, prefixLimit: limit + 1)
            guard bytes.count <= limit else { throw tooLarge }
            return (Data(bytes), file.filename.map(MIMEWords.decode) ?? L10n.string("Attachment"), "\(file.type)/\(file.subtype)")
        }
    }

    static func attachmentWireLimit(encoding: String?, decodedLimit: Int) -> Int {
        switch encoding?.lowercased() {
        case "base64": decodedLimit * 2 + 4
        case "quoted-printable": decodedLimit * 4 + 3
        default: decodedLimit
        }
    }

    private func largeMessage(_ client: IMAPClient, _ ref: IMAPMessageRef, head: IMAPFetch, flags: Set<String>,
                              date: Date) async throws -> MailMessage {
        let structure = head.bodyStructure
        let plain = structure?.firstPart(type: "text", subtype: "plain")
        let html = structure?.firstPart(type: "text", subtype: "html")
        var items = ["BODY.PEEK[HEADER]"]
        for part in [plain, html].compactMap({ $0 }) { items.append("BODY.PEEK[\(part.section)]") }
        let fetched = try await client.fetch(uids: [ref.uid], items: items.joined(separator: " ")).first
        func text(_ part: IMAPBodyStructure?) -> String? {
            guard let part, let data = fetched?.sections[part.section] else { return nil }
            let decoded = MIMETransfer.decode([UInt8](data)[...], encoding: part.encoding)
            return MIMECharset.string(Data(decoded), charset: part.charset).replacingOccurrences(of: "\r\n", with: "\n")
        }
        var message = Self.message(MIMEMessage.parse(fetched?.sections["HEADER"] ?? Data()), id: ref.id, flags: flags, date: date)
        message.html = text(html)
        message.text = GmailText.bodyText(plain: text(plain), html: message.html) ?? ""
        message.snippet = Self.snippet(message.text)
        let bodies = Set([plain, html].compactMap { $0?.section })
        let files = Self.files(structure).filter { !bodies.contains($0.section) }
        let placed = try await pictures(client, ref, structure, in: message.html)
        message.html = placed.html
        message.attachments = files.enumerated().compactMap { index, part in
            if let id = part.contentID, placed.names.contains(MailPictures.name(id)) { return nil }
            return MailAttachment(id: part.section.isEmpty ? "\(index)" : part.section,
                                  name: part.filename.map(MIMEWords.decode) ?? L10n.string("Attachment"),
                                  size: part.size ?? 0, mimeType: "\(part.type)/\(part.subtype)")
        }
        return message
    }

    private func pictures(_ client: IMAPClient, _ ref: IMAPMessageRef, _ structure: IMAPBodyStructure?,
                          in html: String?) async throws -> (html: String?, names: Set<String>) {
        let cited = MailPictures.names(in: html)
        var left = Self.attachmentWireLimit(encoding: "base64", decodedLimit: MailPictures.messageLimit)
        let wanted = Self.leaves(structure).filter { part in
            guard part.type == "image", let id = part.contentID, cited.contains(MailPictures.name(id)), let size = part.size,
                  size <= Self.attachmentWireLimit(encoding: part.encoding, decodedLimit: MailPictures.pictureLimit),
                  size <= left else { return false }
            left -= size
            return true
        }
        guard !wanted.isEmpty else { return (html, []) }
        let items = wanted.map { "BODY.PEEK[\($0.section)]" }.joined(separator: " ")
        let budget = wanted.reduce(65536) { $0 + ($1.size ?? 0) }
        let fetched: IMAPFetch?
        do {
            fetched = try await client.fetch(uids: [ref.uid], items: items, maximumResponseBytes: budget).first
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if error is MailSocketFailure || (error as? IMAPFailure) == .responseTooLarge { drop() }
            return (html, [])
        }
        var found: [String: Data] = [:]
        for part in wanted {
            guard let id = part.contentID, let encoded = fetched?.sections[part.section] else { continue }
            let bytes = MIMETransfer.decode([UInt8](encoded)[...], encoding: part.encoding, prefixLimit: MailPictures.pictureLimit + 1)
            found[MailPictures.name(id)] = Data(bytes)
        }
        return MailPictures.placing(found, in: html)
    }


    private static func leaves(_ structure: IMAPBodyStructure?) -> [IMAPBodyStructure] {
        guard let structure else { return [] }
        return structure.isMultipart ? structure.parts.flatMap(leaves) : [structure]
    }

    private static func files(_ structure: IMAPBodyStructure?) -> [IMAPBodyStructure] {
        guard let structure else { return [] }
        if structure.isMultipart { return structure.parts.flatMap(files) }
        return structure.isAttachment ? [structure] : []
    }

    static func message(_ part: MIMEPart, id: String, flags: Set<String>, date: Date) -> MailMessage {
        func addresses(_ name: String) -> [MailAddress] {
            MailAddressList.parse(part.header(name) ?? "").map { MailAddress(name: $0.name.map(MIMEWords.decode), address: $0.address) }
        }
        let text = part.bodyText
        let placed = MailPictures.placing(part.pictures, in: part.html)
        return MailMessage(
            id: id,
            from: addresses("From").first ?? MailAddress(address: ""),
            to: addresses("To"),
            cc: addresses("Cc"),
            bcc: addresses("Bcc"),
            date: date,
            subject: MIMEWords.decode(part.header("Subject") ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            snippet: snippet(text),
            text: text,
            html: placed.html,
            attachments: part.attachments.enumerated().compactMap { index, file in
                if let id = file.header("Content-ID"), placed.names.contains(MailPictures.name(id)) { return nil }
                return MailAttachment(id: "\(index)", name: file.shownName, size: file.body.count,
                                      mimeType: file.contentType)
            },
            isDraft: flags.contains("\\draft"),
            isUnread: !flags.contains("\\seen"),
            messageID: part.header("Message-ID")?.trimmingCharacters(in: .whitespaces),
            references: [part.header("References"), part.header("In-Reply-To")].compactMap { $0 }.first,
            replyTo: addresses("Reply-To"),
            unsubscribe: MailUnsubscribe(header: part.header))
    }

    private static func snippet(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(MIMESnippet.limit))
    }

    func archive(_ client: IMAPClient) async throws -> String {
        if let archive = try await folder(client, .archive) { return archive }
        let inbox = try await mailboxList(client).first { $0.rawName.caseInsensitiveCompare("INBOX") == .orderedSame }
        do {
            try await client.create("Archive")
        } catch IMAPFailure.refused {
            guard let delimiter = inbox?.delimiter else { throw IMAPFailure.refused("CREATE Archive") }
            try await client.create("INBOX\(delimiter)Archive")
        }
        mailboxes = nil
        if let archive = try await folder(client, .archive) { return archive }
        guard let archive = try await mailboxList(client).first(where: { Self.path($0).last == "Archive" })?.rawName else {
            throw Self.gone
        }
        return archive
    }

    func saveDraft(_ composition: MailComposition) async throws -> String {
        var message = GmailOutgoingMessage()
        message.from = address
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
        message.date = now()
        message.messageID = Self.messageID(for: address)
        message.inlineImages = try composition.inlineImages.map { image in
            let data = try Data(contentsOf: image.fileURL)
            return GmailOutgoingMessage.InlineImage(contentID: image.contentID, filename: image.filename,
                                                    mimeType: image.mimeType, data: data)
        }
        message.attachments = try composition.attachments.map { try GmailAttachmentFiles.attachment($0) }
        let earlier = try composition.draftID.map(IMAPMessageRef.parse)
        let messageID = message.messageID ?? ""
        let date = message.date ?? now()
        let saved = try await run(retrying: false) { client in
            var outgoing = message
            if let forwarded = composition.forwardedMessageID { outgoing.attachments += try await self.files(client, of: forwarded) }
            if composition.keepsDraftFiles, let earlier {
                outgoing.attachments += composition.originals(among: try await self.files(client, of: earlier.id), named: \.filename)
            }
            let bytes = outgoing.attachments.reduce(0) { $0 + $1.data.count }
                + outgoing.inlineImages.reduce(0) { $0 + $1.data.count }
            guard bytes <= GmailAttachmentFiles.limit else { throw GmailOutgoingMessage.Problem.attachmentsTooLarge(bytes: bytes) }
            guard let drafts = try await self.folder(client, .drafts) else {
                throw MailFailure(kind: .unavailable, message: L10n.string("This account has no Drafts folder."))
            }
            let appended = try await client.append(drafts, message: Data(outgoing.mime.utf8), flags: ["\\Draft", "\\Seen"], date: date)
            let selection = try await self.select(client, drafts, fresh: true)
            guard let validity = selection.uidValidity else { throw IMAPFailure.unexpected("The folder has no UIDVALIDITY.") }
            var uid = appended
            if uid == nil { uid = try await self.recent(client, selection, messageID: messageID) }
            guard let uid else { throw MailFailure(kind: .unavailable, message: Self.gone.message) }
            return IMAPMessageRef(validity: validity, uid: uid, folder: drafts).id
        }
        if let earlier, earlier.id != saved { try? await run { client in try await self.remove(client, earlier) } }
        return saved
    }

    func sendDraft(_ draftID: String) async throws -> MailSentDraft {
        let ref = try IMAPMessageRef.parse(draftID)
        let (raw, messageID) = try await run(retrying: false) { client in
            try await self.open(client, ref)
            guard let raw = try await client.fetch(uids: [ref.uid], items: "BODY.PEEK[]").first?.sections[""] else { throw Self.gone }
            let part = MIMEMessage.parse(raw)
            let recipients = ["To", "Cc", "Bcc"].flatMap { MailAddressList.parse(part.header($0) ?? "").map(\.address) }
            let messageID = Self.messageID(for: self.address)
            let outgoing = Self.replacingMessageID(in: raw, with: messageID)
            try await self.smtp().send(message: Self.withoutBcc(outgoing), from: self.address, recipients: recipients)
            return (outgoing, messageID)
        }
        do {
            try await run { client in
                try await self.fileSent(client, raw, messageID: messageID)
                try await self.remove(client, ref)
            }
            return MailSentDraft(draftKept: false)
        } catch {
            return MailSentDraft(draftKept: true)
        }
    }

    private func fileSent(_ client: IMAPClient, _ raw: Data, messageID: String) async throws {
        if await Self.isGmail(client), settings.smtpHost.caseInsensitiveCompare(Self.gmailSMTP) == .orderedSame { return }
        do {
            guard let sent = try await folder(client, .sent) else { return }
            let selection = try await select(client, sent, fresh: true)
            if try await recent(client, selection, messageID: messageID) != nil { return }
            _ = try await client.append(sent, message: raw, flags: ["\\Seen"], date: now())
        } catch let failure as MailSocketFailure {
            throw failure
        } catch {}
    }

    func discardDraft(_ draftID: String) async throws {
        let ref = try IMAPMessageRef.parse(draftID)
        try await run(retrying: false) { client in try await self.remove(client, ref) }
    }

    private func remove(_ client: IMAPClient, _ ref: IMAPMessageRef) async throws {
        try await open(client, ref)
        guard await Self.isGmail(client), let trash = try await folder(client, .trash), trash != ref.folder else {
            try await client.uidExpunge([ref.uid])
            return
        }
        guard let moved = try await client.uidMove([ref.uid], to: trash) else { return }
        guard try await select(client, trash, fresh: true).uidValidity == moved.validity else { return }
        try await client.uidExpunge(moved.uids)
    }

    static func isGmail(_ client: IMAPClient) async -> Bool {
        await client.capabilities.contains("X-GM-EXT-1")
    }

    private static let gmailSMTP = MailServerPreset.all.first { $0.id == "gmail" }?.smtp.host ?? "smtp.gmail.com"

    private func recent(_ client: IMAPClient, _ selection: IMAPSelection, messageID: String) async throws -> UInt32? {
        guard selection.exists > 0 else { return nil }
        let first = max(1, selection.exists - Self.recentCount + 1)
        return try await client.fetch(sequence: Array(UInt32(first)...UInt32(selection.exists)), items: "UID ENVELOPE")
            .last { $0.envelope?.messageID?.trimmingCharacters(in: .whitespaces) == messageID }?.uid
    }

    private func files(_ client: IMAPClient, of messageID: String) async throws -> [GmailOutgoingMessage.Attachment] {
        let ref = try IMAPMessageRef.parse(messageID)
        try await open(client, ref)
        guard let raw = try await client.fetch(uids: [ref.uid], items: "BODY.PEEK[]").first?.sections[""] else { throw Self.gone }
        return MIMEMessage.parse(raw).attachments.map { file in
            GmailOutgoingMessage.Attachment(filename: file.filename.map(RemoteFileDownload.visible) ?? L10n.string("Attachment"),
                                            mimeType: file.contentType, data: file.body)
        }
    }

    static func replacingMessageID(in raw: Data, with messageID: String) -> Data {
        var output = Data()
        output.reserveCapacity(raw.count + messageID.utf8.count + 16)
        var index = raw.startIndex
        let end = raw.endIndex
        var skipping = false
        var inserted = false
        var usesCRLF = false
        while index < end {
            let lineBreak = raw[index...].firstIndex(of: 0x0A)
            let lineEnd = lineBreak ?? end
            let next = lineBreak.map { raw.index(after: $0) } ?? end
            let line = raw[index..<lineEnd]
            let isCRLF = line.last == 0x0D
            if isCRLF { usesCRLF = true }
            if line.isEmpty || line.elementsEqual([0x0D]) {
                if !inserted {
                    output.append(contentsOf: "Message-ID: \(messageID)\(isCRLF || usesCRLF ? "\r\n" : "\n")".utf8)
                    inserted = true
                }
                output.append(raw[index..<end])
                return output
            }
            if line.first == 0x20 || line.first == 0x09 {
                if !skipping { output.append(raw[index..<next]) }
            } else if headerName(line) == "message-id" {
                skipping = true
                if !inserted {
                    let ending = lineBreak == nil ? (isCRLF ? "\r" : "") : (isCRLF ? "\r\n" : "\n")
                    output.append(contentsOf: "Message-ID: \(messageID)\(ending)".utf8)
                    inserted = true
                }
            } else {
                skipping = false
                output.append(raw[index..<next])
            }
            index = next
        }
        if !inserted {
            if !output.isEmpty, output.last != 0x0A {
                output.append(contentsOf: (usesCRLF ? "\r\n" : "\n").utf8)
            }
            output.append(contentsOf: "Message-ID: \(messageID)\(usesCRLF ? "\r\n" : "\n")".utf8)
        }
        return output
    }

    static func withoutBcc(_ raw: Data) -> Data {
        var output = Data()
        output.reserveCapacity(raw.count)
        var index = raw.startIndex
        let end = raw.endIndex
        var skipping = false
        while index < end {
            let lineBreak = raw[index...].firstIndex(of: 0x0A)
            let lineEnd = lineBreak ?? end
            let next = lineBreak.map { raw.index(after: $0) } ?? end
            let line = raw[index..<lineEnd]
            if line.isEmpty || line.elementsEqual([0x0D]) {
                output.append(raw[index..<end])
                return output
            }
            if line.first == 0x20 || line.first == 0x09 {
                if !skipping { output.append(raw[index..<next]) }
            } else if headerName(line) == "bcc" {
                skipping = true
            } else {
                skipping = false
                output.append(raw[index..<next])
            }
            index = next
        }
        return output
    }

    private static func headerName(_ line: Data.SubSequence) -> String? {
        guard let colon = line.firstIndex(of: 0x3A) else { return nil }
        var name = line[..<colon]
        while let last = name.last, last == 0x20 || last == 0x09 { name = name.dropLast() }
        guard !name.isEmpty, name.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return String(decoding: name, as: UTF8.self).lowercased()
    }

    static func messageID(for address: String) -> String {
        let domain = address.split(separator: "@").last.map(String.init) ?? "yardlet.invalid"
        return "<\(UUID().uuidString.lowercased())@\(domain)>"
    }

    private func smtp() throws -> SMTPClient {
        Self.smtp(settings, password: try password(), sockets: sockets)
    }

    private static func smtp(_ settings: MailServerSettings, password: String, sockets: any MailSocketOpening) -> SMTPClient {
        SMTPClient(opener: sockets, host: settings.smtpHost, port: settings.smtpPort, security: settings.smtpSecurity,
                   username: settings.smtpUsername, password: password)
    }

    func changeCursor() async throws -> String {
        try await run { client in try await self.cursor(client) }
    }

    func changes(since cursor: String) async throws -> MailChanges {
        try await run { client in
            let current = try await self.cursor(client)
            guard current != cursor else { return MailChanges(cursor: current, changed: false, arrivedThreadIDs: []) }
            let old = cursor.split(separator: ":").compactMap { UInt32($0) }
            let new = current.split(separator: ":").compactMap { UInt32($0) }
            guard old.count == 4, new.count == 4, old[0] == new[0] else {
                return MailChanges(cursor: current, changed: true, arrivedThreadIDs: [])
            }
            var arrived: [String] = []
            if new[1] > old[1], let inbox = try await self.folder(client, .inbox) {
                let selection = try await self.select(client, inbox, fresh: true)
                let given = Int(max(selection.uidNext ?? new[1], new[1]) - old[1])
                let count = min(given, Self.pageSize, selection.exists)
                if count > 0 {
                    let tail = Array(UInt32(selection.exists - count + 1)...UInt32(selection.exists))
                    arrived = try await client.fetch(sequence: tail, items: "UID FLAGS").filter { fetch in
                        let flags = Set(fetch.flags.map { $0.lowercased() })
                        return !flags.contains("\\seen") && !flags.contains("\\draft")
                    }
                    .compactMap(\.uid).filter { (old[1]..<new[1]).contains($0) }.sorted()
                    .map { IMAPMessageRef(validity: selection.uidValidity ?? new[0], uid: $0, folder: inbox).id }
                }
            }
            return MailChanges(cursor: current, changed: true, arrivedThreadIDs: arrived)
        }
    }

    private func cursor(_ client: IMAPClient) async throws -> String {
        guard let inbox = try await folder(client, .inbox) else { throw Self.gone }
        let status = try await client.status(inbox)
        return "\(status.uidValidity ?? 0):\(status.uidNext ?? 0):\(status.messages):\(status.unseen)"
    }

    static var gone: MailFailure { .gone }
    static let noSearch = MailFailure(kind: .unavailable,
                                              message: L10n.string("This mail server does not answer searches, so its mail cannot be searched here."))

    func run<T: Sendable>(retrying: Bool = true, _ work: (IMAPClient) async throws -> T) async throws -> T {
        while busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        defer {
            busy = false
            if !waiting.isEmpty { waiting.removeFirst().resume() }
        }
        do {
            do {
                return try await work(try await connection())
            } catch let failure as MailSocketFailure {
                drop()
                guard retrying else { throw failure }
                return try await work(try await connection())
            }
        } catch {
            if error is MailSocketFailure { drop() }
            throw await mailFailure(error)
        }
    }

    private func connection() async throws -> IMAPClient {
        if let client {
            if now().timeIntervalSince(lastUsed) < Self.idleCheck {
                lastUsed = now()
                return client
            }
            if (try? await client.noop()) != nil {
                lastUsed = now()
                return client
            }
            drop()
        }
        let fresh = IMAPClient(opener: sockets, host: settings.imapHost, port: settings.imapPort, security: settings.imapSecurity,
                               username: settings.imapUsername, password: try password())
        try await fresh.connect()
        client = fresh
        selected = nil
        mailboxes = nil
        lastUsed = now()
        return fresh
    }

    func drop() {
        client = nil
        selected = nil
    }

    private func password() throws -> String {
        guard let credential = try credentials.load(id), credential.kind == .password, !credential.accessToken.isEmpty else {
            throw IMAPFailure.signInRefused("No app password is stored for the account.")
        }
        return credential.accessToken
    }

    func resolved(_ client: IMAPClient, _ folderID: String?) async throws -> String {
        if let folderID { return folderID }
        guard let inbox = try await folder(client, .inbox) else { throw Self.gone }
        return inbox
    }

    func select(_ client: IMAPClient, _ raw: String, fresh: Bool = false) async throws -> IMAPSelection {
        if !fresh, selected == raw, let selection = await client.selection { return selection }
        selected = nil
        let selection = try await client.select(raw, readOnly: false)
        selected = raw
        return selection
    }

    func open(_ client: IMAPClient, _ ref: IMAPMessageRef) async throws {
        guard try await select(client, ref.folder).uidValidity == ref.validity else { throw Self.gone }
    }

    private func mailFailure(_ error: Error) async -> Error {
        switch error {
        case IMAPFailure.signInRefused, SMTPFailure.signInRefused:
            drop()
            await refused()
            return MailFailure(kind: .signInRequired, message: L10n.string("The mail server refused the app password."))
        case is MailFailure, is GmailOutgoingMessage.Problem, is ConnectorResponseLimit:
            return error
        default:
            return MailFailure(kind: .unavailable, message: error.localizedDescription)
        }
    }

    private static func checkFailure(_ error: Error) -> MailFailure {
        switch error {
        case let IMAPFailure.signInRefused(text):
            MailFailure(kind: .signInRequired, message: text)
        case let SMTPFailure.signInRefused(code, text):
            MailFailure(kind: .signInRequired, message: "\(code) \(text)")
        default:
            MailFailure(kind: .unavailable, message: error.localizedDescription)
        }
    }
}
