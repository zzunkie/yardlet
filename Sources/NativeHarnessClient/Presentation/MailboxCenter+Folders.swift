import Foundation

extension MailboxCenter {
    func createFolder(_ name: String, in accountID: UUID, under parent: MailboxSelection? = nil) async throws -> MailFolder? {
        let transport = try managing(accountID)
        let parentID = try parent.map { selection -> String in
            guard selection.accountID == accountID, let folder = folder(selection) else { throw MailFailure.noSuchFolder }
            return folder.id
        }
        let id = try await transport.createFolder(name, under: parentID)
        await readFolders(of: accountID)
        return folders[accountID]?.first { $0.id == id }
    }

    func renameFolder(_ selection: MailboxSelection, to name: String) async throws {
        let (accountID, folder) = try ownFolder(selection)
        let transport = try managing(accountID)
        try await transport.renameFolder(folder.id, to: name)
        await readFolders(of: accountID)
        if self.folder(selection) == nil { forgetList(selection) }
    }

    func deleteFolder(_ selection: MailboxSelection) async throws {
        let (accountID, folder) = try ownFolder(selection)
        let transport = try managing(accountID)
        try await transport.deleteFolder(folder.id)
        forgetList(selection)
        await readFolders(of: accountID)
    }

    func deletion(of selection: MailboxSelection) -> MailFolderDeletion? {
        guard let accountID = selection.accountID, folder(selection)?.role == .label else { return nil }
        return abilities(of: accountID).folderDeletion
    }

    func messageCount(in selection: MailboxSelection) async throws -> Int {
        guard let accountID = selection.accountID, let folder = folder(selection) else { throw MailFailure.noSuchFolder }
        guard let transport = transports[accountID] else { throw MailFailure.accountGone }
        return try await transport.messageCount(in: folder.id)
    }

    func canEmpty(_ selection: MailboxSelection) -> Bool {
        guard let accountID = selection.accountID, let role = folder(selection)?.role, role == .trash || role == .spam
        else { return false }
        return abilities(of: accountID).canEmptyFolder
    }

    func emptyingElsewhere(_ selection: MailboxSelection) async -> URL? {
        guard let accountID = selection.accountID, let folder = folder(selection), folder.role.isSetAside,
              !canEmpty(selection) else { return nil }
        return await transports[accountID]?.folderWebURL(folder)
    }

    func empty(_ selection: MailboxSelection) async throws -> MailEmptyResult {
        guard canEmpty(selection), let accountID = selection.accountID, let folder = folder(selection),
              let transport = transports[accountID] else { throw MailFailure.unsupported }
        let result: MailEmptyResult
        do {
            result = try await transport.emptyFolder(folder.id)
        } catch {
            await read(selection, keepsPages: false)
            throw Self.failure(error)
        }
        for key in openedOrder where key.accountID == accountID && folderLists[selection]?.contains(where: { $0.id == key }) == true {
            opened[key] = nil
        }
        openedOrder.removeAll { opened[$0] == nil }
        if folderLists[selection] != nil { await read(selection) }
        await recount(accountID)
        guard result.failed == 0 else {
            throw MailFailure(kind: .unavailable, message: L10n.counted(
                result.failed, "%lld message could not be deleted. Try again.", "%lld messages could not be deleted. Try again."))
        }
        return result
    }

    private func managing(_ accountID: UUID) throws -> any MailAccountTransport {
        guard let transport = transports[accountID] else { throw MailFailure.accountGone }
        guard transport.abilities.managesFolders else { throw MailFailure.unsupported }
        return transport
    }

    private func ownFolder(_ selection: MailboxSelection) throws -> (UUID, MailFolder) {
        guard let accountID = selection.accountID, let folder = folder(selection) else { throw MailFailure.noSuchFolder }
        guard folder.role == .label else { throw MailFailure.unsupported }
        return (accountID, folder)
    }

    private func forgetList(_ selection: MailboxSelection) {
        folderLists[selection] = nil
        folderNextPages[selection] = nil
        listFailures[selection] = nil
        moreFailures[selection] = nil
        if lastChosen == selection { lastChosen = nil }
    }

    private func readFolders(of accountID: UUID) async {
        guard let transport = transports[accountID] else { return }
        let generation = generation
        guard let list = try? await transport.folders(), generation == self.generation else { return }
        if folders[accountID] != list { folders[accountID] = list }
    }
}
