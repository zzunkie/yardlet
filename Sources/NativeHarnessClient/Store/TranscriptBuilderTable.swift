import Foundation

@MainActor
final class TranscriptBuilderTable {
    private var builders: [UUID: TranscriptBuilder] = [:]
    private var unread = Set<UUID>()
    var readNow: ((UUID) -> Void)?

    subscript(id: UUID) -> TranscriptBuilder? {
        get {
            readIfUnread(id)
            return builders[id]
        }
        _modify {
            readIfUnread(id)
            yield &builders[id]
        }
    }

    @discardableResult
    func removeValue(forKey id: UUID) -> TranscriptBuilder? {
        readIfUnread(id)
        return builders.removeValue(forKey: id)
    }

    func expect(_ ids: [UUID]) {
        unread = Set(ids).subtracting(builders.keys)
    }

    func isUnread(_ id: UUID) -> Bool { unread.contains(id) }

    func readIfUnread(_ id: UUID) {
        guard !unread.isEmpty, unread.contains(id) else { return }
        readNow?(id)
    }

    func fill(_ id: UUID, with builder: TranscriptBuilder?) {
        guard unread.remove(id) != nil else { return }
        builders[id] = builder
    }
}
