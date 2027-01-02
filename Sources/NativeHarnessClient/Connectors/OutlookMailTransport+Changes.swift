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
        do { _ = try await perform(threadID, change, in: try await folderIDs(for: change)) } catch let error as MailPartlyMoved {
            throw error.failure
        }
    }

    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult {
        await undo(threadIDs, change, messages: [:])
    }

    func undo(_ threadIDs: [String], _ change: MailThreadChange, messages: [String: [MailMovedMessages]]) async -> MailChangeResult {
        let known: [String: String]
        do { known = try await folderIDs(for: change) } catch {
            return .failing(threadIDs, MailBatch.failure(error))
        }
        return await MailBatch.each(threadIDs, limit: Self.parallelChanges) { id in
            try await self.perform(id, change, in: known, only: messages[id])
        }
    }

    private func folderIDs(for change: MailThreadChange) async throws -> [String: String] {
        let (needed, optional): ([String], [String]) = switch change {
        case .read, .starred: ([], [])
        case .archived: (["inbox"], ["archive"])
        case .notSpam: (["junkemail"], ["inbox"])
        case .untrash: (["deleteditems"], ["inbox"])
        case .trashed: (["deleteditems"], Self.keptWhereTheyAre + ["inbox"])
        case .spam: (["junkemail"], Self.keptWhereTheyAre + ["inbox"])
        case let .moved(from, to): ([from], [to])
        }
        var known: [String: String] = [:]
        for name in needed + optional {
            guard Self.wellKnownNames.contains(name) else { known[name] = name; continue }
            if needed.contains(name) {
                known[name] = try await folderID(name)
            } else {
                known[name] = try? await folderID(name)
            }
        }
        return known
    }

    private func perform(_ threadID: String, _ change: MailThreadChange, in known: [String: String],
                         only undone: [MailMovedMessages]? = nil) async throws -> MailChangeResult.Done {
        let messages = try await conversation(threadID, fields: "id,isRead,isDraft,flag,parentFolderId")
        func id(_ name: String) -> String { known[name] ?? name }
        func inside(_ folder: String) -> [ToolJSON] { messages.filter { $0["parentFolderId"]?.stringValue == id(folder) } }
        func patch(_ message: ToolJSON, _ body: ToolJSON) async throws {
            guard let id = message["id"]?.stringValue else { return }
            _ = try await api.patch(["me", "messages", try GraphAPI.segment(id)], body)
        }
        var moved: [String: MailMovedMessages] = [:]
        func done(to destination: String) -> MailChangeResult.Done {
            let groups = moved.values.sorted { ($0.ids.count, $1.origin) > ($1.ids.count, $0.origin) }
            guard let main = groups.first(where: { $0.origin == known["inbox"] }) ?? groups.first else {
                return MailChangeResult.Done(threadID: threadID, undo: nil, isUnchanged: true)
            }
            return MailChangeResult.Done(threadID: threadID, undo: .moved(from: id(destination), to: main.origin), messages: groups)
        }
        func move(_ moving: [ToolJSON], to destination: String) async throws -> MailChangeResult.Done {
            for message in moving {
                guard let messageID = message["id"]?.stringValue, let origin = message["parentFolderId"]?.stringValue else { continue }
                do {
                    let now = try await self.move(messageID, to: destination)
                    var group = moved[origin] ?? MailMovedMessages(ids: [], origin: origin, was: [])
                    group.ids.append(now)
                    group.was?.append(messageID)
                    moved[origin] = group
                } catch {
                    guard !moved.isEmpty else { throw error }
                    throw MailPartlyMoved(failure: MailBatch.failure(error), done: done(to: destination))
                }
            }
            return done(to: destination)
        }
        func moveAll(to destination: String) async throws -> MailChangeResult.Done {
            guard !messages.isEmpty else { throw MailFailure.gone }
            let there = id(destination)
            let staying = Set(Self.keptWhereTheyAre.compactMap { known[$0] } + [there])
            let moving = messages.filter { !staying.contains($0["parentFolderId"]?.stringValue ?? "") }
            return try await move(moving.isEmpty ? messages.filter { $0["parentFolderId"]?.stringValue != there } : moving, to: destination)
        }
        switch change {
        case let .read(read):
            for message in messages where message["isDraft"] != .bool(true) && message["isRead"] != .bool(read) {
                try await patch(message, .object(["isRead": .bool(read)]))
            }
            return .init(threadID: threadID, undo: .read(!read))
        case .starred(true):
            if let newest = messages.last(where: { $0["isDraft"] != .bool(true) }) {
                try await patch(newest, .object(["flag": .object(["flagStatus": .string("flagged")])]))
            }
            return .init(threadID: threadID, undo: .starred(false))
        case .starred(false):
            for message in messages where message["flag"]?["flagStatus"]?.stringValue == "flagged" {
                try await patch(message, .object(["flag": .object(["flagStatus": .string("notFlagged")])]))
            }
            return .init(threadID: threadID, undo: .starred(true))
        case .archived: return try await move(inside("inbox"), to: "archive")
        case .notSpam: return try await move(inside("junkemail"), to: "inbox")
        case .untrash: return try await move(inside("deleteditems"), to: "inbox")
        case .trashed: return try await moveAll(to: "deleteditems")
        case .spam: return try await moveAll(to: "junkemail")
        case let .moved(from, to):
            let groups = undone ?? [MailMovedMessages(ids: inside(from).compactMap { $0["id"]?.stringValue }, origin: to)]
            for group in groups {
                let wanted = Set(group.ids)
                _ = try await move(inside(from).filter { wanted.contains($0["id"]?.stringValue ?? "") }, to: group.origin)
            }
            guard !moved.isEmpty || groups.contains(where: { !inside($0.origin).isEmpty }) else { throw MailFailure.gone }
            return done(to: groups.last?.origin ?? to)
        }
    }

    private func move(_ messageID: String, to destination: String) async throws -> String {
        let moved = try await api.post(["me", "messages", try GraphAPI.segment(messageID), "move"],
                                       .object(["destinationId": .string(destination)]))
        return moved["id"]?.stringValue ?? messageID
    }

    func folderID(_ folder: String) async throws -> String {
        guard Self.wellKnownNames.contains(folder) else { return folder }
        guard let id = try await api.get(["me", "mailFolders", folder], [URLQueryItem(name: "$select", value: "id")])["id"]?.stringValue
        else { throw MailFailure.noSuchFolder }
        return id
    }

    static let wellKnownNames: Set<String> = Set(wellKnown.map(\.name)).union(keptWhereTheyAre)
}
