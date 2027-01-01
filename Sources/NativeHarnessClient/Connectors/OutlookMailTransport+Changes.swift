import Foundation
import YardletAgentTools

extension OutlookMailTransport {
    var abilities: MailAbilities {
        MailAbilities(movesThreads: true, managesFolders: true, canEmptyFolder: true, supportsPromotionsSplit: true,
                      searchesByConditions: true, folderDeletion: .deletesMessages)
    }

    static let parallelChanges = 4
    static let keptWhereTheyAre = ["sentitems", "drafts"]

    func change(_ threadID: String, _ change: MailThreadChange) async throws {
        _ = try await perform(threadID, change, in: try await folderIDs(for: change))
    }

    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult {
        let known: [String: String]
        do { known = try await folderIDs(for: change) } catch {
            return .failing(threadIDs, MailBatch.failure(error))
        }
        return await MailBatch.each(threadIDs, limit: Self.parallelChanges) { id in
            MailChangeResult.Done(threadID: id, undo: try await self.perform(id, change, in: known))
        }
    }

    private func folderIDs(for change: MailThreadChange) async throws -> [String: String] {
        let names: [String] = switch change {
        case .read, .starred: []
        case .archived: ["inbox"]
        case .notSpam: ["junkemail"]
        case .untrash: ["deleteditems"]
        case .trashed: ["deleteditems"] + Self.keptWhereTheyAre
        case .spam: ["junkemail"] + Self.keptWhereTheyAre
        case let .moved(from, _): [from]
        }
        var known: [String: String] = [:]
        for name in names {
            guard Self.wellKnownNames.contains(name) else { known[name] = name; continue }
            if Self.keptWhereTheyAre.contains(name) {
                known[name] = try? await folderID(name)
            } else {
                known[name] = try await folderID(name)
            }
        }
        return known
    }

    private func perform(_ threadID: String, _ change: MailThreadChange, in known: [String: String]) async throws -> MailThreadChange? {
        let messages = try await conversation(threadID, fields: "id,isRead,isDraft,flag,parentFolderId")
        func patch(_ message: ToolJSON, _ body: ToolJSON) async throws {
            guard let id = message["id"]?.stringValue else { return }
            _ = try await api.patch(["me", "messages", try GraphAPI.segment(id)], body)
        }
        func move(from folder: String, to destination: String) async throws -> Int {
            let source = known[folder] ?? folder
            var moved = 0
            for message in messages where message["parentFolderId"]?.stringValue == source {
                try await self.move(message, to: destination)
                moved += 1
            }
            return moved
        }
        func moveAll(to destination: String) async throws -> String {
            let staying = Set(([destination] + Self.keptWhereTheyAre).compactMap { known[$0] })
            let moving = messages.filter { !staying.contains($0["parentFolderId"]?.stringValue ?? "") }
            guard !moving.isEmpty else { throw MailFailure.gone }
            let origins = Dictionary(grouping: moving.compactMap { $0["parentFolderId"]?.stringValue }, by: { $0 })
            for message in moving { try await self.move(message, to: destination) }
            return origins.max { $0.value.count < $1.value.count }?.key ?? "inbox"
        }
        switch change {
        case let .read(read):
            for message in messages where message["isDraft"] != .bool(true) && message["isRead"] != .bool(read) {
                try await patch(message, .object(["isRead": .bool(read)]))
            }
            return .read(!read)
        case .starred(true):
            if let newest = messages.last(where: { $0["isDraft"] != .bool(true) }) {
                try await patch(newest, .object(["flag": .object(["flagStatus": .string("flagged")])]))
            }
            return .starred(false)
        case .starred(false):
            for message in messages where message["flag"]?["flagStatus"]?.stringValue == "flagged" {
                try await patch(message, .object(["flag": .object(["flagStatus": .string("notFlagged")])]))
            }
            return .starred(true)
        case .archived:
            _ = try await move(from: "inbox", to: "archive")
            return .moved(from: "archive", to: "inbox")
        case .notSpam:
            _ = try await move(from: "junkemail", to: "inbox")
            return .spam
        case .untrash:
            _ = try await move(from: "deleteditems", to: "inbox")
            return .trashed
        case .trashed:
            return .moved(from: "deleteditems", to: try await moveAll(to: "deleteditems"))
        case .spam:
            return .moved(from: "junkemail", to: try await moveAll(to: "junkemail"))
        case let .moved(from, to):
            guard try await move(from: from, to: to) > 0 else { throw MailFailure.gone }
            return .moved(from: to, to: from)
        }
    }

    private func move(_ message: ToolJSON, to destination: String) async throws {
        guard let id = message["id"]?.stringValue else { return }
        _ = try await api.post(["me", "messages", try GraphAPI.segment(id), "move"],
                               .object(["destinationId": .string(destination)]))
    }

    func folderID(_ folder: String) async throws -> String {
        guard Self.wellKnownNames.contains(folder) else { return folder }
        guard let id = try await api.get(["me", "mailFolders", folder], [URLQueryItem(name: "$select", value: "id")])["id"]?.stringValue
        else { throw MailFailure.noSuchFolder }
        return id
    }

    static let wellKnownNames: Set<String> = Set(wellKnown.map(\.name)).union(keptWhereTheyAre)
}
