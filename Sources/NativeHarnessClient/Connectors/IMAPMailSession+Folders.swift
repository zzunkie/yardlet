import Foundation

extension IMAPMailSession {
    func createFolder(_ name: String, under parentID: String?) async throws -> String {
        try await run(retrying: false) { client in
            let boxes = try await self.mailboxList(client, fresh: true)
            let inbox = boxes.first { $0.rawName.caseInsensitiveCompare("INBOX") == .orderedSame }
            let parent = try parentID.map { id in
                guard let box = boxes.first(where: { $0.rawName == id }) else { throw MailFailure.noSuchFolder }
                return box
            }
            let delimiter = parent?.delimiter ?? inbox?.delimiter ?? boxes.lazy.compactMap(\.delimiter).first
            let encoded = IMAPModifiedUTF7.encode(try MailFolderName.checked(name, delimiter: delimiter))
            let raw: String
            if let parent {
                guard let delimiter, !delimiter.isEmpty else { throw MailFailure.unsupported }
                raw = parent.rawName + delimiter + encoded
            } else {
                raw = encoded
            }
            guard !boxes.contains(where: { $0.rawName.caseInsensitiveCompare(raw) == .orderedSame }) else {
                throw MailFailure(kind: .unavailable, message: L10n.string("A mailbox with this name already exists."))
            }
            do {
                try await client.create(raw)
            } catch IMAPFailure.refused where parent == nil {
                guard let delimiter = inbox?.delimiter, !delimiter.isEmpty else { throw IMAPFailure.refused("CREATE") }
                try await client.create("INBOX" + delimiter + encoded)
                self.mailboxes = nil
                return "INBOX" + delimiter + encoded
            }
            self.mailboxes = nil
            return raw
        }
    }

    func renameFolder(_ folderID: String, to name: String) async throws {
        try await run(retrying: false) { client in
            let box = try await self.ownBox(folderID, client)
            let encoded = IMAPModifiedUTF7.encode(try MailFolderName.checked(name, delimiter: box.delimiter))
            var prefix = ""
            if let delimiter = box.delimiter, !delimiter.isEmpty, let range = box.rawName.range(of: delimiter, options: .backwards) {
                prefix = String(box.rawName[..<range.upperBound])
            }
            let raw = prefix + encoded
            guard raw != box.rawName else { return }
            if self.selected == box.rawName { self.selected = nil }
            try await client.rename(box.rawName, to: raw)
            self.mailboxes = nil
        }
    }

    func deleteFolder(_ folderID: String) async throws {
        try await run(retrying: false) { client in
            let box = try await self.ownBox(folderID, client)
            if self.selected == box.rawName {
                guard let inbox = try await self.folder(client, .inbox) else { throw Self.gone }
                _ = try await self.select(client, inbox, fresh: true)
            }
            try await client.delete(box.rawName)
            self.mailboxes = nil
        }
    }

    func messageCount(in folderID: String) async throws -> Int {
        try await run { client in
            guard try await self.mailboxList(client).contains(where: { $0.rawName == folderID }) else { throw MailFailure.noSuchFolder }
            return try await client.status(folderID).messages
        }
    }

    func emptyFolder(_ folderID: String) async throws -> MailEmptyResult {
        try await run(retrying: false) { client in
            let role = Self.roles(try await self.mailboxList(client, fresh: true))[folderID]
            guard role == .trash || role == .spam else { throw MailFailure.unsupported }
            let selection = try await self.select(client, folderID, fresh: true)
            guard selection.exists > 0 else { return MailEmptyResult(deleted: 0, failed: 0) }
            let uids = try await client.uidSearch("ALL")
            guard !uids.isEmpty else { return MailEmptyResult(deleted: 0, failed: 0) }
            try await client.uidExpunge(uids)
            let left = Set(try await client.uidSearch("ALL")).intersection(uids).count
            return MailEmptyResult(deleted: uids.count - left, failed: left)
        }
    }

    private func ownBox(_ folderID: String, _ client: IMAPClient) async throws -> IMAPMailbox {
        let boxes = try await mailboxList(client, fresh: true)
        guard let box = boxes.first(where: { $0.rawName == folderID }) else { throw MailFailure.noSuchFolder }
        guard Self.roles(boxes)[folderID] == nil, box.isSelectable, !box.attributes.contains("\\all"),
              box.rawName.caseInsensitiveCompare("INBOX") != .orderedSame else { throw MailFailure.unsupported }
        return box
    }
}
