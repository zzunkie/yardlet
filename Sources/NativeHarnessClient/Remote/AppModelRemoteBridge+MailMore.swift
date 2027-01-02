import Foundation
import YardletRemote

extension AppModelRemoteBridge {
    static func mailAccounts(of center: MailboxCenter) -> RemoteMailWire.Accounts {
        var abilities: [String: RemoteMailWire.Abilities] = [:]
        for account in center.accounts {
            guard let transport = center.transport(for: account.id) else { continue }
            abilities[account.id.uuidString] = RemoteMailWire.Abilities(transport.abilities,
                                                                       readsAttachments: transport.readsAttachments)
        }
        return RemoteMailWire.Accounts(accounts: center.accounts, abilities: abilities, favorites: center.favorites)
    }

    static func setMailFavorites(_ data: Data?, in center: MailboxCenter) async throws -> Data {
        let asked = try RemoteMailWire.decode(RemoteMailWire.Favorites.self, data)
        guard let base = asked.base else { throw RemoteError(.badRequest, "setFavorites takes the list it changes as base") }
        guard asked.favorites.count <= MailFavorites.limit else {
            throw RemoteError(.badRequest, "At most \(MailFavorites.limit) favorites")
        }
        let accounts = Set(center.accounts.map(\.id))
        let answer = center.setFavorites(MailFavorites.checked(asked.favorites, accounts: accounts), ifStill: base)
        return RemoteMailWire.encode(RemoteMailWire.Favorites(favorites: answer.kept, applied: answer.applied))
    }

    static func mail(_ action: String, _ call: RemoteMailWire.Call,
                     through transport: any MailAccountTransport) async throws -> Data? {
        let abilities = transport.abilities
        switch action {
        case "changeMany":
            guard let change = call.change, let ids = call.threadIDs, !ids.isEmpty,
                  ids.count <= RemoteProtocol.maxMailChangeThreads,
                  ids.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1_024 }) else {
                throw RemoteError(.badRequest, "changeMany takes a change and 1 to \(RemoteProtocol.maxMailChangeThreads) threads")
            }
            let moved = call.messages ?? [:]
            guard moved.isEmpty || call.undoes == true, Set(moved.keys).isSubset(of: ids) else {
                throw RemoteError(.badRequest, "Only an undo names the messages of its own threads")
            }
            try await check(change, undoes: call.undoes == true, moved: moved, through: transport)
            let result = call.undoes == true ? await transport.undo(ids, change, messages: moved) : await transport.change(ids, change)
            return RemoteMailWire.encode(RemoteMailWire.ChangeResult(result))
        case "find":
            guard abilities.searchesByConditions, var search = call.search, !search.isEmpty else {
                throw RemoteError(.badRequest, "find takes search conditions")
            }
            search.accountID = call.accountID
            if let folderID = search.folderID { _ = try await ownFolder(folderID, through: transport) }
            return RemoteMailWire.encode(try await transport.find(search, pageToken: call.pageToken))
        case "createFolder":
            guard abilities.managesFolders, let name = call.name else { throw RemoteError(.badRequest, "createFolder takes a name") }
            if let parentID = call.parentID { _ = try await ownFolder(parentID, through: transport) }
            let id = try await transport.createFolder(try MailFolderName.checked(name), under: call.parentID)
            return RemoteMailWire.encode(RemoteMailWire.Value(value: id))
        case "renameFolder":
            guard abilities.managesFolders, let folderID = call.folderID, let name = call.name else {
                throw RemoteError(.badRequest, "renameFolder takes a mailbox and a name")
            }
            try await ownLabel(folderID, through: transport)
            try await transport.renameFolder(folderID, to: try MailFolderName.checked(name))
            return Data("{}".utf8)
        case "deleteFolder":
            guard abilities.managesFolders, let folderID = call.folderID else {
                throw RemoteError(.badRequest, "deleteFolder takes a mailbox")
            }
            try await ownLabel(folderID, through: transport)
            try await transport.deleteFolder(folderID)
            return Data("{}".utf8)
        case "messageCount":
            let folder = try await ownFolder(try folderID(call), through: transport)
            return RemoteMailWire.encode(RemoteMailWire.Count(count: try await transport.messageCount(in: folder.id)))
        case "emptyFolder":
            let folder = try await ownFolder(try folderID(call), through: transport)
            guard abilities.canEmptyFolder, folder.role.isSetAside else {
                throw RemoteError(.badRequest, "Only the Trash or Spam of an account that empties them")
            }
            let emptied = try await transport.emptyFolder(folder.id)
            return RemoteMailWire.encode(RemoteMailWire.Emptied(deleted: emptied.deleted, failed: emptied.failed))
        case "folderWebURL":
            let folder = try await ownFolder(try folderID(call), through: transport)
            return RemoteMailWire.encode(RemoteMailWire.Value(value: await transport.folderWebURL(folder)?.absoluteString ?? ""))
        default:
            return nil
        }
    }

    private static func folderID(_ call: RemoteMailWire.Call) throws -> String {
        guard let id = call.folderID ?? call.folder?.id, !id.isEmpty else { throw RemoteError(.badRequest, "Missing mailbox") }
        return id
    }

    private static func ownFolder(_ id: String, through transport: any MailAccountTransport) async throws -> MailFolder {
        guard let folder = try await transport.folders().first(where: { $0.id == id }) else { throw MailFailure.noSuchFolder }
        return folder
    }

    private static func ownLabel(_ id: String, through transport: any MailAccountTransport) async throws {
        guard try await ownFolder(id, through: transport).role == .label else {
            throw RemoteError(.badRequest, "Only a mailbox the person made can be renamed or deleted")
        }
    }

    static func check(_ change: MailThreadChange, undoes: Bool = false, moved: [String: [MailMovedMessages]] = [:],
                      through transport: any MailAccountTransport) async throws {
        guard transport.abilities.allows(change) else { throw RemoteError(.badRequest, "This account can't make that change") }
        guard case let .moved(from, to) = change else { return }
        let origins = Set(moved.values.joined().map(\.origin))
        try await checkMove(from: from, to: origins.union([to]), undoes: undoes, through: transport)
    }

    private static func checkMove(from: String, to destinations: Set<String>, undoes: Bool,
                                  through transport: any MailAccountTransport) async throws {
        let folders = try await transport.folders()
        func defaults(_ roles: [MailFolderRole]) -> [String] {
            roles.flatMap { role in [MailProvider.gmail, .outlook].map { role.defaultID(for: $0) } }
        }
        let targets = folders.filter { destinations.contains($0.id) }
        guard targets.count == destinations.count else { throw MailFailure.otherAccount }
        let setAside = Set(folders.filter(\.role.isSetAside).map(\.id) + defaults([.spam, .trash]))
        guard undoes || setAside.contains(from) || targets.allSatisfy({ $0.role != .sent && $0.role != .drafts }) else {
            throw RemoteError(.badRequest, "Mail doesn't move there")
        }
        guard Set(folders.map(\.id) + defaults([.inbox, .archive, .spam, .trash])).contains(from) else { throw MailFailure.noSuchFolder }
    }

    func mailAttachment(data: Data?) async -> Result<RemoteMailFile, RemoteError> {
        guard let center = model?.mailbox, center.isEnabled else {
            return .failure(RemoteError(.unavailable, "The mailbox is off on this computer"))
        }
        return await Self.mailFile(data, in: center)
    }

    func mailFileGeneration(data: Data?) async -> Int? {
        guard let center = model?.mailbox, center.isEnabled,
              let call = try? RemoteMailWire.decode(RemoteMailWire.Call.self, data),
              center.account(call.accountID).flatMap({ center.transport(for: $0.id) })?.readsAttachments == true else { return nil }
        return center.fileGeneration
    }

    static func mailFile(_ data: Data?, in center: MailboxCenter) async -> Result<RemoteMailFile, RemoteError> {
        do {
            let call = try RemoteMailWire.decode(RemoteMailWire.Call.self, data)
            guard let transport = center.account(call.accountID).flatMap({ center.transport(for: $0.id) }) else {
                return .failure(RemoteError(.notFound, "No such mail account"))
            }
            guard transport.readsAttachments else { return .failure(RemoteError(.unavailable, "This account's files can't be read")) }
            guard let file = call.attachment, let messageID = call.messageID, !messageID.isEmpty, let limit = call.limit,
                  (1...MailAttachmentFiles.largest).contains(limit), file.size >= 0 else {
                return .failure(RemoteError(.badRequest, "attachment takes a message's file and a limit"))
            }
            guard file.size <= limit else { return .failure(RemoteError(.tooLarge, "The file is larger than the limit asked for")) }
            let bytes = try await center.readFile(of: call.accountID) {
                try await transport.attachment(file, of: messageID, limit: limit) { _ in }
            }
            guard bytes.count <= limit else { return .failure(RemoteError(.tooLarge, "The file is larger than the limit asked for")) }
            return .success(RemoteMailFile(name: MailAttachmentDownload.safeName(file.name),
                                           mediaType: file.mimeType.isEmpty ? "application/octet-stream" : file.mimeType,
                                           data: bytes))
        } catch let error as RemoteError {
            return .failure(error)
        } catch is CancellationError {
            return .failure(RemoteError(.notFound, "The file's account is no longer read here"))
        } catch is ConnectorResponseLimit {
            return .failure(RemoteError(.tooLarge, "The file is larger than the limit asked for"))
        } catch {
            if MailboxCenter.isSignInRefusal(error) { return .failure(RemoteError(.unavailable, "Sign in again", reason: .signIn)) }
            let failure = MailboxCenter.failure(error)
            return .failure(RemoteError(failure.kind == .gone ? .notFound : .unavailable, failure.message, reason: .failed))
        }
    }
}
