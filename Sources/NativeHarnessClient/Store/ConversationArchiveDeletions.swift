import Foundation

final class ConversationArchiveDeletions: @unchecked Sendable {
    let file: URL
    private let lock = NSLock()
    private let reading = NSLock()
    private var waiting: Set<UUID> = []
    private var withdrawn: Set<UUID> = []
    private var saved: Set<UUID>?
    private var isRead = false

    init(beside archive: URL) {
        let name = archive.deletingPathExtension().lastPathComponent + "-deletions.json"
        file = archive.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
    }

    func add(_ taskID: UUID) {
        lock.withLock {
            waiting.insert(taskID)
            withdrawn.remove(taskID)
        }
        save()
    }

    func remove(_ taskID: UUID) {
        let mayChange = lock.withLock {
            if !isRead { withdrawn.insert(taskID) }
            return waiting.remove(taskID) != nil || !isRead
        }
        if mayChange { save() }
    }

    func all() -> Set<UUID> {
        try? read()
        let (ids, isSaved) = lock.withLock { (waiting, waiting == saved) }
        if !isSaved { save() }
        return ids
    }

    private func save() {
        StateFileWriter.shared.write(file) { [self] in
            try read()
            guard let ids = lock.withLock({ waiting == saved ? nil : waiting }) else { return }
            let contents = ids.isEmpty ? nil : try JSONEncoder().encode(ids.map(\.uuidString).sorted())
            try StateFile.write(contents, to: file, isPrivate: true)
            lock.withLock { saved = ids }
        }
    }

    private func read() throws {
        try reading.withLock {
            guard !lock.withLock({ isRead }) else { return }
            var kept: Set<UUID>? = []
            if let data = try StateFile.data(file) {
                kept = (try? JSONDecoder().decode([String].self, from: data)).map { Set($0.compactMap { UUID(uuidString: $0) }) }
            }
            lock.withLock {
                waiting.formUnion((kept ?? []).subtracting(withdrawn))
                withdrawn = []
                saved = kept
                isRead = true
            }
        }
    }
}
