import Foundation
import YardletRemote

struct RemoteMailTransport: MailAccountTransport {
    typealias Call = RemoteMailWire.Call
    let accountID: UUID
    let told: RemoteMailWire.Abilities?
    let call: @Sendable (String, Data?, [URL]) async throws -> Data
    let readPart: @Sendable (Data) async -> RemoteResponse
    let reconnected: @Sendable () async -> Bool

    init(accountID: UUID, told: RemoteMailWire.Abilities? = nil,
         call: @escaping @Sendable (String, Data?, [URL]) async throws -> Data,
         readPart: @escaping @Sendable (Data) async -> RemoteResponse = { _ in .failure("", RemoteError(.unavailable)) },
         reconnected: @escaping @Sendable () async -> Bool = { false }) {
        self.accountID = accountID
        self.told = told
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
        guard abilities.allows(change) else { return .failing(threadIDs, .unsupported) }
        guard told != nil else {
            return await MailBatch.each(threadIDs) { id in
                try await self.change(id, change)
                return MailChangeResult.Done(threadID: id, undo: nil)
            }
        }
        let unique = threadIDs.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var result = MailChangeResult()
        for start in stride(from: 0, to: unique.count, by: RemoteProtocol.maxMailChangeThreads) {
            let ids = Array(unique[start..<min(unique.count, start + RemoteProtocol.maxMailChangeThreads)])
            do {
                let answer: RemoteMailWire.ChangeResult = try await ask("changeMany",
                                                                        Call(accountID: accountID, change: change, threadIDs: ids))
                result.merge(answer.result(asked: ids))
            } catch {
                result.merge(.failing(ids, MailBatch.failure(error)))
            }
        }
        return result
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
        let answer = try await call("saveDraft", RemoteMailWire.encode(arguments), composition.attachments)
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
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-remote-mail-\(UUID().uuidString)",
                                                                      directoryHint: .isDirectory)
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
            throw MailFailure(kind: .signInRequired, message: L10n.string("Sign in to this account again in Settings › Connectors."))
        case let .failure(.refused(error?)) where error.code == .notFound:
            throw MailFailure(kind: .gone, message: error.message)
        case let .failure(.refused(error?)) where error.code == .tooLarge:
            throw ConnectorResponseLimit(maximumBytes: limit)
        case let .failure(.refused(error?)):
            throw MailFailure(kind: .unavailable, message: error.message)
        case .failure:
            throw MailFailure(kind: .unavailable, message: L10n.string("This file could not be downloaded"))
        }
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
