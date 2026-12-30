import Foundation
import YardletRemote

protocol TranscriptRepository {
    func load(for sessionID: UUID) -> [TranscriptEntry]
    func save(_ entries: [TranscriptEntry], for sessionID: UUID)
    func remove(for sessionID: UUID)
    func isUnsaved(_ sessionID: UUID) -> Bool
}

extension TranscriptRepository {
    func isUnsaved(_ sessionID: UUID) -> Bool { false }
}

struct UserDefaultsTranscriptRepository: TranscriptRepository {
    let defaults: UserDefaults
    let keyPrefix: String

    init(
        defaults: UserDefaults = .yardlet,
        keyPrefix: String = "NativeHarnessClient.transcript."
    ) {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    func load(for sessionID: UUID) -> [TranscriptEntry] {
        guard let data = defaults.data(forKey: keyPrefix + sessionID.uuidString) else { return [] }
        return (try? JSONDecoder().decode([TranscriptEntry].self, from: data)) ?? []
    }

    func save(_ entries: [TranscriptEntry], for sessionID: UUID) {
        let bounded = Array(entries.suffix(500))
        guard !bounded.isEmpty,
              let data = try? JSONEncoder().encode(bounded) else {
            remove(for: sessionID)
            return
        }
        defaults.set(data, forKey: keyPrefix + sessionID.uuidString)
    }

    func remove(for sessionID: UUID) {
        let key = keyPrefix + sessionID.uuidString
        guard defaults.object(forKey: key) != nil else { return }
        defaults.removeObject(forKey: key)
    }
}

final class FileTranscriptRepository: TranscriptRepository, @unchecked Sendable {
    static let limit = 500
    static let minimumChangesBytes = 64 * 1024

    let directoryURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()
    private var stored: [UUID: Stored] = [:]
    private var unread: Set<UUID> = []
    private var readLate: [UUID: [TranscriptEntry]] = [:]
    private var unsaved: Set<UUID> = []

    private struct Stored {
        var entries: [TranscriptEntry]
        var snapshotBytes: Int
        var changesBytes: Int
    }

    private struct Row: Decodable {
        let id: UUID
        var entry: TranscriptEntry?

        private enum CodingKeys: String, CodingKey { case id }

        init(_ entry: TranscriptEntry) {
            id = entry.id
            self.entry = entry
        }

        init(from decoder: any Decoder) throws {
            entry = try? TranscriptEntry(from: decoder)
            id = entry?.id ?? (try? decoder.container(keyedBy: CodingKeys.self).decode(UUID.self, forKey: .id)) ?? UUID()
        }
    }

    private struct Change: Codable {
        var snapshot: Int?
        var from: UUID?
        var entry: TranscriptEntry?
    }

    init(directoryURL: URL, fileManager: FileManager = .default) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.fileManager = fileManager
    }

    func load(for sessionID: UUID) -> [TranscriptEntry] {
        lock.lock()
        defer { lock.unlock() }
        readLate[sessionID] = nil
        return read(sessionID) ?? []
    }

    private func read(_ sessionID: UUID) -> [TranscriptEntry]? {
        stored[sessionID] = nil
        let saved: (snapshot: Data?, changes: Data?)
        do {
            saved = (try StateFile.data(snapshotURL(for: sessionID)), try StateFile.data(changesURL(for: sessionID)))
        } catch {
            unread.insert(sessionID)
            return nil
        }
        unread.remove(sessionID)
        guard let snapshot = saved.snapshot else {
            removeChanges(for: sessionID)
            return []
        }
        guard var rows = try? JSONDecoder().decode([Row].self, from: snapshot) else {
            StateFile.setAside(snapshotURL(for: sessionID))
            if saved.changes != nil { KeptFile.setAside(changesURL(for: sessionID)) }
            try? StateFile.remove(changesURL(for: sessionID))
            return []
        }
        if rows.contains(where: { $0.entry == nil }) { KeptFile.setAside(snapshotURL(for: sessionID)) }
        guard let changes = saved.changes else {
            let entries = rows.compactMap(\.entry)
            stored[sessionID] = Stored(entries: entries, snapshotBytes: snapshot.count, changesBytes: 0)
            return entries
        }
        let decoder = JSONDecoder()
        var lines = changes.split(separator: 10, omittingEmptySubsequences: false)
        let isComplete = lines.last?.isEmpty == true
        if isComplete { lines.removeLast() }
        guard let first = lines.first, (try? decoder.decode(Change.self, from: first))?.snapshot == snapshot.count else {
            let entries = rows.compactMap(\.entry)
            removeChanges(for: sessionID)
            stored[sessionID] = Stored(entries: entries, snapshotBytes: snapshot.count, changesBytes: 0)
            return entries
        }
        var index = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var readAll = isComplete
        var isDamaged = false
        for (position, line) in lines.enumerated().dropFirst() {
            guard let change = try? decoder.decode(Change.self, from: line) else {
                readAll = false
                if isComplete || position < lines.count - 1 { isDamaged = true }
                continue
            }
            if let from = change.from, let start = index[from] {
                rows.removeFirst(start)
                index = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
            if let entry = change.entry {
                if let position = index[entry.id] { rows[position].entry = entry } else {
                    index[entry.id] = rows.count
                    rows.append(Row(entry))
                }
            }
        }
        if isDamaged { KeptFile.setAside(changesURL(for: sessionID)) }
        let result = Array(rows.compactMap(\.entry).suffix(Self.limit))
        if readAll {
            stored[sessionID] = Stored(entries: result, snapshotBytes: snapshot.count, changesBytes: changes.count)
        }
        return result
    }

    func save(_ entries: [TranscriptEntry], for sessionID: UUID) {
        var bounded = Array(entries.suffix(Self.limit))
        guard !bounded.isEmpty else {
            if !lock.withLock({ unread.contains(sessionID) }) { remove(for: sessionID) }
            return
        }
        lock.lock()
        defer { lock.unlock() }
        if unread.contains(sessionID) {
            guard let earlier = read(sessionID) else {
                note(sessionID, saved: false)
                return
            }
            StateFile.settle(snapshotURL(for: sessionID))
            StateFile.settle(changesURL(for: sessionID))
            readLate[sessionID] = earlier
        }
        if let earlier = readLate[sessionID] {
            let new = Set(bounded.map(\.id))
            bounded = Array((earlier.filter { !new.contains($0.id) } + bounded).suffix(Self.limit))
        }
        if let previous = stored[sessionID], let changes = Self.changes(from: previous.entries, to: bounded) {
            if changes.isEmpty {
                stored[sessionID]?.entries = bounded
                note(sessionID, saved: true)
                return
            }
            let encoder = JSONEncoder()
            var data = Data()
            for change in (previous.changesBytes == 0 ? [Change(snapshot: previous.snapshotBytes)] : []) + changes {
                guard let line = try? encoder.encode(change) else { data.removeAll(); break }
                data.append(line)
                data.append(10)
            }
            if !data.isEmpty,
               previous.changesBytes + data.count <= max(previous.snapshotBytes, Self.minimumChangesBytes),
               appendChanges(data, creating: previous.changesBytes == 0, for: sessionID) {
                stored[sessionID] = Stored(entries: bounded, snapshotBytes: previous.snapshotBytes,
                                           changesBytes: previous.changesBytes + data.count)
                note(sessionID, saved: true)
                return
            }
        }
        writeSnapshot(bounded, for: sessionID)
    }

    func remove(for sessionID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        stored[sessionID] = nil
        unread.remove(sessionID)
        readLate[sessionID] = nil
        StateFile.settle(snapshotURL(for: sessionID))
        removeChanges(for: sessionID)
        try? StateFile.remove(snapshotURL(for: sessionID))
        note(sessionID, saved: true)
    }

    func isUnsaved(_ sessionID: UUID) -> Bool { lock.withLock { unsaved.contains(sessionID) } }

    private func note(_ sessionID: UUID, saved: Bool) {
        guard unsaved.contains(sessionID) == saved else { return }
        if saved { unsaved.remove(sessionID) } else { unsaved.insert(sessionID) }
        StateFile.report(snapshotURL(for: sessionID), saved: saved)
    }

    private static func changes(from old: [TranscriptEntry], to new: [TranscriptEntry]) -> [Change]? {
        guard let first = new.first, Set(new.lazy.map(\.id)).count == new.count else { return nil }
        let start: Int? = old.isEmpty ? 0 : old.firstIndex(where: { $0.id == first.id })
        guard let start, old.count - start <= new.count else { return nil }
        var changes = start > 0 ? [Change(from: first.id)] : []
        for (offset, entry) in old[start...].enumerated() {
            guard new[offset].id == entry.id else { return nil }
            if new[offset] != entry { changes.append(Change(entry: new[offset])) }
        }
        changes += new[(old.count - start)...].map { Change(entry: $0) }
        return changes
    }

    private func writeSnapshot(_ entries: [TranscriptEntry], for sessionID: UUID) {
        stored[sessionID] = nil
        guard let data = try? JSONEncoder().encode(entries) else { return }
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            try StateFile.write(data, to: snapshotURL(for: sessionID))
            removeChanges(for: sessionID)
            stored[sessionID] = Stored(entries: entries, snapshotBytes: data.count, changesBytes: 0)
            note(sessionID, saved: true)
        } catch {
            note(sessionID, saved: false)
        }
    }

    private func appendChanges(_ data: Data, creating: Bool, for sessionID: UUID) -> Bool {
        let url = changesURL(for: sessionID)
        if creating { return (try? data.write(to: url)) != nil }
        guard let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    private func removeChanges(for sessionID: UUID) {
        let changes = changesURL(for: sessionID)
        StateFile.settle(changes)
        try? StateFile.remove(changes)
    }

    private func snapshotURL(for sessionID: UUID) -> URL {
        directoryURL.appending(path: "\(sessionID.uuidString).json")
    }

    private func changesURL(for sessionID: UUID) -> URL {
        directoryURL.appending(path: "\(sessionID.uuidString).jsonl")
    }
}

struct MigratingTranscriptRepository: TranscriptRepository {
    let primary: any TranscriptRepository
    let legacy: any TranscriptRepository

    func load(for sessionID: UUID) -> [TranscriptEntry] {
        let current = primary.load(for: sessionID)
        guard current.isEmpty else { return current }
        let previous = legacy.load(for: sessionID)
        guard !previous.isEmpty else { return [] }
        primary.save(previous, for: sessionID)
        if !primary.load(for: sessionID).isEmpty {
            legacy.remove(for: sessionID)
        }
        return previous
    }

    func save(_ entries: [TranscriptEntry], for sessionID: UUID) {
        primary.save(entries, for: sessionID)
    }

    func remove(for sessionID: UUID) {
        primary.remove(for: sessionID)
        legacy.remove(for: sessionID)
    }

    func isUnsaved(_ sessionID: UUID) -> Bool { primary.isUnsaved(sessionID) }
}
