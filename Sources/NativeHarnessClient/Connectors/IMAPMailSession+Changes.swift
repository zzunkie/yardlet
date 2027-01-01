import Foundation

extension IMAPMailSession {
    nonisolated var isGmailHost: Bool {
        settings.preset == "gmail" || settings.imapHost.caseInsensitiveCompare("imap.gmail.com") == .orderedSame
    }

    static let promotionsSearch = "X-GM-RAW \(IMAPClient.quoted("category:promotions OR category:social"))"
    static let primarySearch = "X-GM-RAW \(IMAPClient.quoted("-category:promotions -category:social"))"

    func change(_ ids: [String], _ change: MailThreadChange) async -> MailChangeResult {
        var result = MailChangeResult()
        var groups: [String: [(id: String, ref: IMAPMessageRef)]] = [:]
        for id in ids where !(groups.values.contains { $0.contains { $0.id == id } }) {
            guard let ref = try? IMAPMessageRef.parse(id) else { result.failed[id] = .gone; continue }
            groups["\(ref.validity):\(ref.folder)", default: []].append((id, ref))
        }
        for key in groups.keys.sorted() {
            guard let refs = groups[key] else { continue }
            do {
                let done = try await run(retrying: !change.movesThread) { client in
                    try await self.apply(change, to: refs, client)
                }
                result.merge(done)
            } catch {
                result.merge(.failing(refs.map(\.id), MailBatch.failure(error)))
            }
        }
        return result
    }

    private func apply(_ change: MailThreadChange, to refs: [(id: String, ref: IMAPMessageRef)],
                       _ client: IMAPClient) async throws -> MailChangeResult {
        guard let first = refs.first?.ref else { return MailChangeResult() }
        try await open(client, first)
        let uids = refs.map(\.ref.uid)
        var result = MailChangeResult()
        switch change {
        case let .read(read):
            try await client.uidStore(uids, adding: read, flags: ["\\Seen"])
            for (id, _) in refs { result.done[id] = .init(threadID: id, undo: .read(!read)) }
            return result
        case let .starred(starred):
            try await client.uidStore(uids, adding: starred, flags: ["\\Flagged"])
            for (id, _) in refs { result.done[id] = .init(threadID: id, undo: .starred(!starred)) }
            return result
        default:
            break
        }
        let destination = try await self.destination(of: change, client)
        guard destination != first.folder else {
            for (id, _) in refs { result.done[id] = .init(threadID: id, undo: nil) }
            return result
        }
        let moved = try await client.uidMove(uids, to: destination)
        let placed = moved.map { Dictionary(zip($0.sources.isEmpty && uids.count == 1 ? uids : $0.sources, $0.uids),
                                            uniquingKeysWith: { first, _ in first }) } ?? [:]
        for (id, ref) in refs {
            if let moved, let uid = placed[ref.uid] {
                let now = IMAPMessageRef(validity: moved.validity, uid: uid, folder: destination).id
                result.done[id] = .init(threadID: now, undo: .moved(from: destination, to: first.folder))
            } else {
                result.done[id] = .init(threadID: id, undo: nil)
            }
        }
        return result
    }

    private func destination(of change: MailThreadChange, _ client: IMAPClient) async throws -> String {
        switch change {
        case .archived: return try await archive(client)
        case .notSpam, .untrash:
            guard let inbox = try await folder(client, .inbox) else { throw Self.gone }
            return inbox
        case .trashed:
            guard let trash = try await folder(client, .trash) else {
                throw MailFailure(kind: .unavailable, message: L10n.string("This account has no Trash folder."))
            }
            return trash
        case .spam:
            guard let spam = try await folder(client, .spam) else {
                throw MailFailure(kind: .unavailable, message: L10n.string("This account has no spam folder."))
            }
            return spam
        case let .moved(_, to):
            guard try await mailboxList(client).contains(where: { $0.rawName == to && $0.isSelectable }) else {
                throw MailFailure.noSuchFolder
            }
            return to
        case .read, .starred:
            throw MailFailure.unsupported
        }
    }

    func inbox(_ part: MailInboxPart, pageToken: String?) async throws -> MailPage {
        guard part != .all else { return try await list(nil, pageToken: pageToken) }
        return try await run { client in
            guard await Self.isGmail(client) else {
                return part == .promotions ? MailPage(threads: [], nextPageToken: nil)
                    : try await self.page(client, nil, pageToken: pageToken)
            }
            guard let inbox = try await self.folder(client, .inbox) else { throw Self.gone }
            let selection = try await self.select(client, inbox, fresh: pageToken == nil)
            guard let validity = selection.uidValidity else { throw IMAPFailure.unexpected("The folder has no UIDVALIDITY.") }
            let found = try await client.uidSearch(part == .promotions ? Self.promotionsSearch : Self.primarySearch).sorted()
            var end = found.count
            if let pageToken {
                let parts = pageToken.split(separator: ":")
                if parts.count == 3, parts[0] == "gm", UInt32(parts[1]) == validity, let left = Int(parts[2]) { end = min(left, end) }
            }
            guard end > 0 else { return MailPage(threads: [], nextPageToken: nil) }
            let start = max(0, end - Self.pageSize)
            let fetched = try await client.fetch(uids: Array(found[start..<end]), items: Self.listItems)
            let threads = fetched.compactMap { self.summary($0, folder: inbox, validity: validity) }.sorted { $0.date > $1.date }
            return MailPage(threads: threads, nextPageToken: start > 0 ? "gm:\(validity):\(start)" : nil)
        }
    }

    func find(_ query: MailSearchQuery) async throws -> MailPage {
        try await run { client in
            let boxes = try await self.mailboxList(client)
            let roles = Self.roles(boxes)
            let searched: [String]
            if let folder = query.folderID {
                guard boxes.contains(where: { $0.rawName == folder && $0.isSelectable }) else { throw MailFailure.noSuchFolder }
                searched = [folder]
            } else {
                searched = [MailFolderRole.inbox, .archive, .sent].compactMap { role in roles.first { $0.value == role }?.key }
            }
            let criteria = await Self.isGmail(client) ? "X-GM-RAW \(IMAPClient.quoted(query.gmailQuery()))" : query.imapCriteria()
            var threads: [MailThreadSummary] = []
            for raw in searched {
                let selection = try await self.select(client, raw, fresh: true)
                guard let validity = selection.uidValidity, selection.exists > 0 else { continue }
                let found: [UInt32]
                do { found = try await client.search(criteria) } catch IMAPFailure.refused { throw Self.noSearch }
                guard !found.isEmpty else { continue }
                threads += try await client.fetch(sequence: Array(found.sorted().suffix(Self.pageSize)), items: Self.listItems)
                    .compactMap { self.summary($0, folder: raw, validity: validity) }
            }
            return MailPage(threads: Array(threads.filter(query.admits).sorted { $0.date > $1.date }.prefix(Self.pageSize)),
                            nextPageToken: nil)
        }
    }
}
