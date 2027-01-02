import Foundation

enum MailInboxPart: String, Codable, Hashable, Sendable {
    case all
    case primary
    case promotions
}

enum MailFolderDeletion: String, Codable, Hashable, Sendable {
    case keepsMessages
    case deletesMessages
}

struct MailAbilities: Codable, Hashable, Sendable {
    var movesThreads = false
    var managesFolders = false
    var canEmptyFolder = false
    var supportsPromotionsSplit = false
    var searchesByConditions = false
    var folderDeletion: MailFolderDeletion = .deletesMessages

    static let basic = MailAbilities()

    func allows(_ change: MailThreadChange) -> Bool {
        !change.needsMovingAbility || movesThreads
    }
}

struct MailMovedMessages: Codable, Hashable, Sendable {
    var ids: [String]
    var origin: String
    var was: [String]? = nil

    var renamed: [String: String] {
        guard let was, was.count == ids.count else { return [:] }
        return Dictionary(zip(was, ids), uniquingKeysWith: { _, new in new }).filter { $0.key != $0.value }
    }
}

struct MailPartlyMoved: Error {
    let failure: MailFailure
    let done: MailChangeResult.Done
}

struct MailChangeResult: Equatable, Sendable {
    struct Done: Equatable, Sendable {
        var threadID: String
        var undo: MailThreadChange?
        var messages: [MailMovedMessages]? = nil
        var isUnchanged = false
    }

    var done: [String: Done] = [:]
    var failed: [String: MailFailure] = [:]
    var partly: [String: Done] = [:]

    mutating func merge(_ other: MailChangeResult) {
        done.merge(other.done) { _, new in new }
        failed.merge(other.failed) { _, new in new }
        partly.merge(other.partly) { _, new in new }
    }

    static func failing(_ ids: [String], _ failure: MailFailure) -> MailChangeResult {
        MailChangeResult(failed: Dictionary(ids.map { ($0, failure) }, uniquingKeysWith: { first, _ in first }))
    }
}

struct MailEmptyResult: Equatable, Sendable {
    var deleted: Int
    var failed: Int
}

enum MailBatch {
    static let parallelChanges = 4

    static func each(_ ids: [String], limit: Int = parallelChanges,
                     _ work: @escaping @Sendable (String) async throws -> MailChangeResult.Done) async -> MailChangeResult {
        var result = MailChangeResult()
        let unique = ids.withoutRepeats()
        await withTaskGroup(of: (String, Result<MailChangeResult.Done, Error>).self) { group in
            var next = 0
            func start() {
                guard next < unique.count else { return }
                let id = unique[next]
                next += 1
                group.addTask {
                    do { return (id, .success(try await work(id))) } catch { return (id, .failure(error)) }
                }
            }
            for _ in 0..<max(1, limit) { start() }
            for await (id, outcome) in group {
                switch outcome {
                case let .success(done): result.done[id] = done
                case let .failure(error):
                    result.failed[id] = failure(error)
                    result.partly[id] = (error as? MailPartlyMoved)?.done
                }
                start()
            }
        }
        return result
    }

    static func failure(_ error: Error) -> MailFailure {
        if let failure = error as? MailFailure { return failure }
        if let partly = error as? MailPartlyMoved { return partly.failure }
        return MailFailure(kind: .unavailable, message: error.localizedDescription)
    }
}

extension Sequence where Element: Hashable {
    func withoutRepeats() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}

extension MailThreadChange {
    var plainUndo: MailThreadChange? {
        switch self {
        case let .read(read): .read(!read)
        case let .starred(starred): .starred(!starred)
        case .trashed: .untrash
        case .spam: .notSpam
        case let .moved(from, to): .moved(from: to, to: from)
        case .archived, .notSpam, .untrash: nil
        }
    }
}

extension MailAccountTransport {
    var abilities: MailAbilities { .basic }

    func inbox(_ part: MailInboxPart, pageToken: String?) async throws -> MailPage {
        guard part != .promotions else { return MailPage(threads: [], nextPageToken: nil) }
        return try await inbox(pageToken: pageToken)
    }

    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult {
        guard abilities.allows(change) else { return .failing(threadIDs, .unsupported) }
        return await MailBatch.each(threadIDs) { id in
            try await self.change(id, change)
            return MailChangeResult.Done(threadID: id, undo: change.needsMovingAbility ? change.plainUndo : nil)
        }
    }

    func undo(_ threadIDs: [String], _ change: MailThreadChange, messages: [String: [MailMovedMessages]]) async -> MailChangeResult {
        await self.change(threadIDs, change)
    }

    func find(_ query: MailSearchQuery, pageToken: String?) async throws -> MailPage {
        let page = try await search(query.plainWords, pageToken: pageToken)
        return MailPage(threads: page.threads.filter(query.admits), nextPageToken: page.nextPageToken)
    }

    func createFolder(_ name: String, under parentID: String?) async throws -> String { throw MailFailure.unsupported }
    func renameFolder(_ folderID: String, to name: String) async throws { throw MailFailure.unsupported }
    func deleteFolder(_ folderID: String) async throws { throw MailFailure.unsupported }
    func messageCount(in folderID: String) async throws -> Int { throw MailFailure.unsupported }
    func emptyFolder(_ folderID: String) async throws -> MailEmptyResult { throw MailFailure.unsupported }
    func folderWebURL(_ folder: MailFolder) async -> URL? { nil }
}

enum MailFolderName {
    static let longest = 200

    static func checked(_ name: String, delimiter: String? = nil) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= longest,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !trimmed.contains("*"), !trimmed.contains("%"),
              delimiter.map({ $0.isEmpty || !trimmed.contains($0) }) ?? true else {
            throw MailFailure(kind: .unavailable, message: L10n.string("A mailbox name can't be empty or hold that character."))
        }
        return trimmed
    }
}
