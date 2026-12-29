import Foundation

final class CachedCodexTimelineItemRepository: CodexTimelineItemRepository {
    private let base: any CodexTimelineItemRepository
    private let writer: CodexRecordWriter<[CodexPersistedTimelineItem]>
    private var items: [UUID: [CodexPersistedTimelineItem]] = [:]

    init(_ base: any CodexTimelineItemRepository) {
        self.base = base
        nonisolated(unsafe) let files = base
        writer = CodexRecordWriter(label: "Yardlet.CodexCards", save: { files.save($0, for: $1) }, remove: { files.remove(for: $0) })
    }

    func load(for sessionID: UUID) -> [CodexPersistedTimelineItem] {
        if let cached = items[sessionID] { return cached }
        let loaded = base.load(for: sessionID)
        items[sessionID] = loaded
        return loaded
    }

    func save(_ items: [CodexPersistedTimelineItem], for sessionID: UUID) {
        self.items[sessionID] = items
        writer.enqueue(.save(items), for: sessionID)
    }

    func remove(for sessionID: UUID) {
        items[sessionID] = []
        writer.enqueue(.remove, for: sessionID)
    }

    @MainActor
    func flushed() async {
        await writer.flushed()
    }

    func flush() {
        writer.flush()
    }
}

private final class CodexRecordWriter<Record: Sendable>: @unchecked Sendable {
    enum Write {
        case save(Record)
        case remove
    }

    private let save: @Sendable (Record, UUID) -> Void
    private let remove: @Sendable (UUID) -> Void
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var waiting: [UUID: Write] = [:]

    init(label: String, save: @escaping @Sendable (Record, UUID) -> Void, remove: @escaping @Sendable (UUID) -> Void) {
        self.save = save
        self.remove = remove
        queue = DispatchQueue(label: label, qos: .utility)
    }

    func enqueue(_ write: Write, for sessionID: UUID) {
        let queued = lock.withLock {
            defer { waiting[sessionID] = write }
            return waiting[sessionID] != nil
        }
        guard !queued else { return }
        queue.async { [self] in
            guard let write = lock.withLock({ waiting.removeValue(forKey: sessionID) }) else { return }
            switch write {
            case let .save(record): save(record, sessionID)
            case .remove: remove(sessionID)
            }
        }
    }

    func flush() {
        queue.sync {}
    }

    func flushed() async {
        let queue = queue
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
    }
}

final class CachedCodexPendingServerRequestRepository: CodexPendingServerRequestRepository {
    private let base: any CodexPendingServerRequestRepository
    private let writer: CodexRecordWriter<[CodexPendingServerRequest]>
    private var requests: [UUID: [CodexPendingServerRequest]] = [:]

    init(_ base: any CodexPendingServerRequestRepository) {
        self.base = base
        nonisolated(unsafe) let saved = base
        writer = CodexRecordWriter(label: "Yardlet.CodexRequests", save: { saved.save($0, for: $1) },
                                   remove: { saved.remove(for: $0) })
    }

    func load(for sessionID: UUID) -> [CodexPendingServerRequest] {
        if let cached = requests[sessionID] { return cached }
        let loaded = base.load(for: sessionID)
        requests[sessionID] = loaded
        return loaded
    }

    func save(_ requests: [CodexPendingServerRequest], for sessionID: UUID) {
        self.requests[sessionID] = requests
        writer.enqueue(.save(requests), for: sessionID)
    }

    func remove(for sessionID: UUID) {
        requests[sessionID] = []
        writer.enqueue(.remove, for: sessionID)
    }

    @MainActor
    func flushed() async {
        await writer.flushed()
    }

    func flush() {
        writer.flush()
    }
}
