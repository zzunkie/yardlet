import Foundation
import YardletRemote

struct RemoteMailTransport: MailAccountTransport {
    typealias Call = RemoteMailWire.Call
    let accountID: UUID
    let told: RemoteMailWire.Abilities?
    let call: @Sendable (String, Data?, [URL]) async throws -> Data
    let readPart: @Sendable (Data) async -> RemoteResponse
    let reconnected: @Sendable () async -> Bool
    let hostName: String

    init(accountID: UUID, told: RemoteMailWire.Abilities? = nil, hostName: String = "",
         call: @escaping @Sendable (String, Data?, [URL]) async throws -> Data,
         readPart: @escaping @Sendable (Data) async -> RemoteResponse = { _ in .failure("", RemoteError(.unavailable)) },
         reconnected: @escaping @Sendable () async -> Bool = { false }) {
        self.accountID = accountID
        self.told = told
        self.hostName = hostName
        self.call = call
        self.readPart = readPart
        self.reconnected = reconnected
    }

    var abilities: MailAbilities { told?.mailbox ?? .basic }
    var readsAttachments: Bool { told?.readsAttachments == true }

    func folders() async throws -> [MailFolder] {
        try await ask("folders", Call(accountID: accountID))
    }

    func inbox(pageToken: String?) async throws -> MailPage {
        try await ask("inbox", Call(accountID: accountID, pageToken: pageToken))
    }

    func inbox(_ part: MailInboxPart, pageToken: String?) async throws -> MailPage {
        guard abilities.supportsPromotionsSplit, part != .all else {
            guard part != .promotions else { return MailPage(threads: [], nextPageToken: nil) }
            return try await inbox(pageToken: pageToken)
        }
        return try await ask("inbox", Call(accountID: accountID, pageToken: pageToken, part: part))
    }

    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage {
        try await ask("list", Call(accountID: accountID, pageToken: pageToken, folder: folder))
    }

    func search(_ query: String, pageToken: String?) async throws -> MailPage {
        try await ask("search", Call(accountID: accountID, pageToken: pageToken, query: query))
    }

    func find(_ query: MailSearchQuery, pageToken: String?) async throws -> MailPage {
        guard abilities.searchesByConditions else {
            let page = try await search(query.plainWords, pageToken: pageToken)
            return MailPage(threads: page.threads.filter(query.admits), nextPageToken: page.nextPageToken)
        }
        return try await ask("find", Call(accountID: accountID, pageToken: pageToken, search: query))
    }

    func thread(_ threadID: String) async throws -> MailThread {
        try await ask("thread", Call(accountID: accountID, threadID: threadID))
    }

    func change(_ threadID: String, _ change: MailThreadChange) async throws {
        _ = try await call("change", RemoteMailWire.encode(Call(accountID: accountID, threadID: threadID, change: change)), [])
    }

    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult {
        await changeMany(threadIDs, change, undoes: false, messages: [:])
    }

    func undo(_ threadIDs: [String], _ change: MailThreadChange, messages: [String: [MailMovedMessages]]) async -> MailChangeResult {
        await changeMany(threadIDs, change, undoes: true, messages: messages)
    }

    private func changeMany(_ threadIDs: [String], _ change: MailThreadChange, undoes: Bool,
                            messages: [String: [MailMovedMessages]]) async -> MailChangeResult {
        guard abilities.allows(change) else { return .failing(threadIDs, .unsupported) }
        guard told != nil else {
            return await MailBatch.each(threadIDs) { id in
                try await self.change(id, change)
                return MailChangeResult.Done(threadID: id, undo: nil)
            }
        }
        var result = MailChangeResult()
        for ids in Self.batches(threadIDs.withoutRepeats(), messages, most: change.movesThread ? Self.movesAtOnce
                                                                                               : RemoteProtocol.maxMailChangeThreads) {
            do {
                let moved = Dictionary(uniqueKeysWithValues: ids.compactMap { id in messages[id].map { (id, $0) } })
                let call = Call(accountID: accountID, change: change, threadIDs: ids, undoes: undoes ? true : nil,
                                messages: moved.isEmpty ? nil : moved)
                let answer: RemoteMailWire.ChangeResult = try await ask("changeMany", call)
                result.merge(answer.result(asked: ids))
            } catch {
                result.merge(.failing(ids, MailBatch.failure(error)))
            }
        }
        return result
    }

    static let movesAtOnce = 40
    static let largestChange = 512 * 1_024

    static func batches(_ ids: [String], _ messages: [String: [MailMovedMessages]], most: Int) -> [[String]] {
        var batches: [[String]] = [], batch: [String] = [], bytes = 0
        for id in ids {
            var size = RemoteMailWire.encode([id]).count
            if let moved = messages[id] { size += RemoteMailWire.encode([id: moved]).count }
            if !batch.isEmpty, batch.count == most || bytes + size > largestChange {
                batches.append(batch)
                (batch, bytes) = ([], 0)
            }
            batch.append(id)
            bytes += size
        }
        return batch.isEmpty ? batches : batches + [batch]
    }

    func createFolder(_ name: String, under parentID: String?) async throws -> String {
        guard abilities.managesFolders else { throw MailFailure.unsupported }
        let value: RemoteMailWire.Value = try await ask("createFolder", Call(accountID: accountID, name: name, parentID: parentID))
        return value.value
    }

    func renameFolder(_ folderID: String, to name: String) async throws {
        guard abilities.managesFolders else { throw MailFailure.unsupported }
        _ = try await call("renameFolder", RemoteMailWire.encode(Call(accountID: accountID, name: name, folderID: folderID)), [])
    }

    func deleteFolder(_ folderID: String) async throws {
        guard abilities.managesFolders else { throw MailFailure.unsupported }
        _ = try await call("deleteFolder", RemoteMailWire.encode(Call(accountID: accountID, folderID: folderID)), [])
    }

    func messageCount(in folderID: String) async throws -> Int {
        guard told != nil else { throw MailFailure.unsupported }
        let count: RemoteMailWire.Count = try await ask("messageCount", Call(accountID: accountID, folderID: folderID))
        return count.count
    }

    func emptyFolder(_ folderID: String) async throws -> MailEmptyResult {
        guard abilities.canEmptyFolder else { throw MailFailure.unsupported }
        let emptied: RemoteMailWire.Emptied = try await ask("emptyFolder", Call(accountID: accountID, folderID: folderID))
        return MailEmptyResult(deleted: emptied.deleted, failed: emptied.failed)
    }

    func folderWebURL(_ folder: MailFolder) async -> URL? {
        guard told != nil, let value: RemoteMailWire.Value = try? await ask("folderWebURL",
                                                                            Call(accountID: accountID, folderID: folder.id)),
              let url = URL(string: value.value), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    func saveDraft(_ composition: MailComposition) async throws -> String {
        let arguments = Call(accountID: accountID, composition: RemoteMailWire.Composition(composition))
        let uploads = composition.attachments + composition.inlineImages.map(\.fileURL)
        let answer = try await call("saveDraft", RemoteMailWire.encode(arguments), uploads)
        return try decode(RemoteMailWire.Value.self, answer).value
    }

    func sendDraft(_ draftID: String) async throws -> MailSentDraft {
        _ = try await call("sendDraft", RemoteMailWire.encode(Call(accountID: accountID, draftID: draftID)), [])
        return MailSentDraft(draftKept: false)
    }

    func discardDraft(_ draftID: String) async throws {
        _ = try await call("discardDraft", RemoteMailWire.encode(Call(accountID: accountID, draftID: draftID)), [])
    }

    func draftID(forMessage messageID: String) async throws -> String {
        let value: RemoteMailWire.Value = try await ask("draftID", Call(accountID: accountID, messageID: messageID))
        return value.value
    }

    func changeCursor() async throws -> String {
        let value: RemoteMailWire.Value = try await ask("changeCursor", Call(accountID: accountID))
        return value.value
    }

    func changes(since cursor: String) async throws -> MailChanges {
        try await ask("changes", Call(accountID: accountID, cursor: cursor))
    }

    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        guard readsAttachments else { throw MailFailure(kind: .unavailable, message: L10n.string("This file can't be opened here.")) }
        guard file.size <= limit else { throw ConnectorResponseLimit(maximumBytes: limit) }
        let folder = MailAttachmentFiles.passingFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let accountID = accountID, readPart = readPart
        let result = await RemoteFileDownload.read(into: folder, largest: limit, through: { offset in
            let asked = Call(accountID: accountID, messageID: messageID, attachment: file, limit: limit, offset: offset)
            return await readPart(RemoteMailWire.encode(asked))
        }, reconnected: reconnected, progress: { read in
            progress(read.size > 0 ? Double(read.received) / Double(read.size) : 1)
        })
        switch result {
        case let .success(read):
            return try await Task.detached(priority: .userInitiated) { try Data(contentsOf: read.url) }.value
        case .failure(.tooLarge): throw ConnectorResponseLimit(maximumBytes: limit)
        case .failure(.cancelled): throw CancellationError()
        case let .failure(.refused(error?)) where error.reason == .signIn:
            throw MailFailure(kind: .signInRequired,
                              message: L10n.format("Sign in to this account again in %@'s Settings › Connectors.", hostName))
        case let .failure(.refused(error?)) where error.code == .notFound:
            throw MailFailure(kind: .gone, message: await words(for: error))
        case let .failure(.refused(error?)) where error.code == .tooLarge:
            throw ConnectorResponseLimit(maximumBytes: limit)
        case let .failure(.refused(error?)):
            throw MailFailure(kind: .unavailable, message: await words(for: error))
        case .failure:
            throw MailFailure(kind: .unavailable, message: L10n.string("This file could not be downloaded"))
        }
    }

    private func words(for error: RemoteError) async -> String {
        guard error.reason == nil else { return await RemoteHostModel.message(for: error, host: hostName) }
        guard error.code != .rateLimited else { return L10n.string("Too many requests. Try again in a moment.") }
        return L10n.string("This file can't be opened here.")
    }

    private func ask<Value: Decodable>(_ action: String, _ arguments: Call) async throws -> Value {
        try decode(Value.self, try await call(action, RemoteMailWire.encode(arguments), []))
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        do { return try RemoteMailWire.decode(type, data) } catch {
            throw MailFailure(kind: .unavailable, message: L10n.string("The mailbox's answer could not be read."))
        }
    }
}
