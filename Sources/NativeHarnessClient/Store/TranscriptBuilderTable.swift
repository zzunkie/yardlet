import Foundation

@MainActor
final class TranscriptBuilderTable {
    private var builders: [UUID: TranscriptBuilder] = [:]
    private var unread = Set<UUID>()
    private var readsWhenAsked = false
    var readNow: ((UUID) -> Void)?

    subscript(id: UUID) -> TranscriptBuilder? {
        get {
            readIfUnread(id)
            return builders[id]
        }
        _modify {
            readIfUnread(id)
            yield &builders[id]
            if builders[id] != nil { unread.remove(id) }
        }
    }

    @discardableResult
    func removeValue(forKey id: UUID) -> TranscriptBuilder? {
        readIfUnread(id)
        unread.remove(id)
        return builders.removeValue(forKey: id)
    }

    func expect(_ ids: [UUID], readsWhenAsked: Bool = true) {
        self.readsWhenAsked = readsWhenAsked
        unread = Set(ids).subtracting(builders.keys)
    }

    func expectAgain(_ id: UUID) {
        if builders[id] == nil { unread.insert(id) }
    }

    func isUnread(_ id: UUID) -> Bool { unread.contains(id) }

    func readIfUnread(_ id: UUID) {
        guard readsWhenAsked, !unread.isEmpty, unread.contains(id) else { return }
        readNow?(id)
    }

    func fill(_ id: UUID, with builder: TranscriptBuilder?) {
        guard unread.remove(id) != nil else { return }
        builders[id] = builder
    }
}
