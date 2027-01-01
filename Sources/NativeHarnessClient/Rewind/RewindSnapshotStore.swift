import Foundation
import YardletRemote

struct RewindWorkspaceCache: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let stamp: RewindFileStamp
        let digest: String
    }

    let root: String
    var savedAt: Date
    var lastUsedAt: Date
    var entries: [String: Entry]
}

final class RewindSnapshotStore: @unchecked Sendable {
    static let folderName = "rewind-snapshots"

    let directory: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var caches: [String: RewindWorkspaceCache] = [:]
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    init(directory: URL) {
        self.directory = directory
    }

    private var blobs: URL { directory.appending(path: "blobs", directoryHint: .isDirectory) }
    private var tasks: URL { directory.appending(path: "tasks", directoryHint: .isDirectory) }
    private var workspaces: URL { directory.appending(path: "workspaces", directoryHint: .isDirectory) }
    private var scratch: URL { directory.appending(path: "tmp", directoryHint: .isDirectory) }

    private func blobURL(_ digest: String) -> URL {
        blobs.appending(path: String(digest.prefix(2)), directoryHint: .isDirectory).appending(path: digest)
    }

    private func turnsFolder(_ taskID: UUID) -> URL {
        tasks.appending(path: taskID.uuidString, directoryHint: .isDirectory).appending(path: "turns", directoryHint: .isDirectory)
    }

    private func reappliesFolder(_ taskID: UUID) -> URL {
        tasks.appending(path: taskID.uuidString, directoryHint: .isDirectory).appending(path: "reapply", directoryHint: .isDirectory)
    }

    private func cacheURL(_ root: String) -> URL {
        workspaces.appending(path: RewindFileSystem.digest(of: root).prefix(32) + ".json")
    }

    func hasBlob(_ digest: String) -> Bool {
        fileManager.fileExists(atPath: blobURL(digest).nativePath)
    }

    func ingest(_ source: URL) throws -> (digest: String, size: Int64) {
        #if os(Windows)
        if case let .file(stamp) = RewindFileSystem.kind(at: source), stamp.size <= Self.readAtOnceLimit {
            return try ingestReadingOnce(source)
        }
        #endif
        return try ingestCopying(source)
    }

    private static let readAtOnceLimit: Int64 = 32 * 1024 * 1024

    private func ingestReadingOnce(_ source: URL) throws -> (digest: String, size: Int64) {
        let data = try Data(contentsOf: source)
        let digest = RewindFileSystem.digest(of: data)
        let destination = blobURL(digest)
        if case let .file(stamp) = RewindFileSystem.kind(at: destination), stamp.size == Int64(data.count) {
            return (digest, stamp.size)
        }
        let copy = scratch.appending(path: UUID().uuidString)
        do { try data.write(to: copy) } catch {
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            try data.write(to: copy)
        }
        do { try KeptFile.move(copy, onto: destination) } catch {
            try? fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try KeptFile.move(copy, onto: destination) } catch {
                try? fileManager.removeItem(at: copy)
                throw error
            }
        }
        return (digest, Int64(data.count))
    }

    private func ingestCopying(_ source: URL) throws -> (digest: String, size: Int64) {
        let copy = scratch.appending(path: UUID().uuidString)
        do { try fileManager.copyItem(at: source, to: copy) } catch {
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: copy)
        }
        defer { try? fileManager.removeItem(at: copy) }
        let digest = try RewindFileSystem.digest(of: copy)
        guard case let .file(stamp) = RewindFileSystem.kind(at: copy) else { throw CocoaError(.fileReadUnknown) }
        let destination = blobURL(digest)
        if !fileManager.fileExists(atPath: destination.nativePath) {
            do { try fileManager.moveItem(at: copy, to: destination) } catch {
                try? fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                do { try fileManager.moveItem(at: copy, to: destination) } catch {
                    guard fileManager.fileExists(atPath: destination.nativePath) else { throw error }
                }
            }
        }
        return (digest, stamp.size)
    }

    func blobData(_ digest: String) throws -> Data {
        try KeptFile.patiently { try Data(contentsOf: blobURL(digest)) }
    }

    func checkedBlob(_ digest: String) throws -> Data {
        let data = try blobData(digest)
        guard RewindFileSystem.digest(of: data) == digest else {
            dropBlob(digest)
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    func ingestWhole(_ source: URL) throws -> (digest: String, size: Int64) {
        let blob = try ingest(source)
        guard !hasWholeBlob(blob.digest) else { return blob }
        let again = try ingest(source)
        guard hasWholeBlob(again.digest) else { throw CocoaError(.fileReadCorruptFile) }
        return again
    }

    func hasWholeBlob(_ digest: String) -> Bool { (try? checkedBlob(digest)) != nil }

    private func dropBlob(_ digest: String) {
        try? fileManager.removeItem(at: blobURL(digest))
        lock.withLock { caches.removeAll() }
        for url in jsonFiles(in: workspaces) {
            guard var cache = try? decoder.decode(RewindWorkspaceCache.self, from: Data(contentsOf: url)),
                  cache.entries.values.contains(where: { $0.digest == digest }) else { continue }
            cache.entries = cache.entries.filter { $0.value.digest != digest }
            try? write(cache, to: url)
        }
    }

    func save(_ record: TurnSnapshotRecord) throws {
        try write(record, to: turnsFolder(record.taskID).appending(path: record.id.uuidString + ".json"))
    }

    func turns(of taskID: UUID) -> [TurnSnapshotRecord] {
        read(TurnSnapshotRecord.self, in: turnsFolder(taskID)).sorted { $0.startedAt < $1.startedAt }
    }

    func save(_ record: RewindReapplyRecord) throws {
        try write(record, to: reappliesFolder(record.taskID).appending(path: record.id.uuidString + ".json"))
    }

    func reapplyRecord(_ id: UUID, of taskID: UUID) -> RewindReapplyRecord? {
        let url = reappliesFolder(taskID).appending(path: id.uuidString + ".json")
        guard case let .value(record) = saved(RewindReapplyRecord.self, at: url) else { return nil }
        return record
    }

    func reapplyRecords(of taskID: UUID) -> [RewindReapplyRecord] {
        read(RewindReapplyRecord.self, in: reappliesFolder(taskID)).sorted { $0.createdAt < $1.createdAt }
    }

    func removeReapplyRecord(_ id: UUID, of taskID: UUID) {
        try? fileManager.removeItem(at: reappliesFolder(taskID).appending(path: id.uuidString + ".json"))
    }

    func cache(for root: String) -> RewindWorkspaceCache? {
        if let cache = lock.withLock({ caches[root] }) { return cache }
        guard let cache = try? decoder.decode(RewindWorkspaceCache.self, from: Data(contentsOf: cacheURL(root))),
              cache.root == root else { return nil }
        lock.withLock { caches[root] = caches[root] ?? cache }
        return cache
    }

    func save(_ cache: RewindWorkspaceCache) throws {
        lock.withLock { caches[cache.root] = cache }
        try write(cache, to: cacheURL(cache.root))
    }

    func deleteTask(_ taskID: UUID) {
        try? fileManager.removeItem(at: tasks.appending(path: taskID.uuidString, directoryHint: .isDirectory))
    }

    func removeCaches(keeping roots: Set<String>) {
        var used = Set(roots.map { cacheURL($0).lastPathComponent })
        for taskID in taskIDs() {
            for record in turns(of: taskID) { used.insert(cacheURL(record.workspaceRoot).lastPathComponent) }
            for record in read(RewindReapplyRecord.self, in: reappliesFolder(taskID)) {
                used.insert(cacheURL(record.workspaceRoot).lastPathComponent)
            }
        }
        for url in jsonFiles(in: workspaces) where !used.contains(url.lastPathComponent) {
            try? fileManager.removeItem(at: url)
        }
        lock.withLock { caches = caches.filter { used.contains(cacheURL($0.key).lastPathComponent) } }
    }

    func taskIDs() -> [UUID] {
        ((try? fileManager.contentsOfDirectory(atPath: tasks.nativePath)) ?? []).compactMap(UUID.init(uuidString:))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try StateFile.write(encoder.encode(value), to: url)
    }

    private func read<T: Decodable>(_ type: T.Type, in folder: URL) -> [T] {
        let names = (try? fileManager.contentsOfDirectory(atPath: folder.nativePath)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap {
            guard case let .value(value) = saved(T.self, at: folder.appending(path: $0)) else { return nil }
            return value
        }
    }

    private enum Saved<Value> {
        case value(Value)
        case broken
        case unread
    }

    private func saved<T: Decodable>(_ type: T.Type, at url: URL) -> Saved<T> {
        guard let data = try? KeptFile.patiently({ try Data(contentsOf: url) }) else { return .unread }
        return (try? decoder.decode(T.self, from: data)).map(Saved.value) ?? .broken
    }

    private func savedOrRemoved<T: Decodable>(_ type: T.Type, at url: URL, isWhole: inout Bool) -> T? {
        switch saved(type, at: url) {
        case let .value(value): return value
        case .broken: try? fileManager.removeItem(at: url)
        case .unread: isWhole = false
        }
        return nil
    }

    private func jsonFiles(in folder: URL) -> [URL] {
        ((try? fileManager.contentsOfDirectory(atPath: folder.nativePath)) ?? [])
            .filter { $0.hasSuffix(".json") }.map { folder.appending(path: $0) }
    }

    func evict(limits: FileRewindLimits, now: Date = Date(), keeping held: Set<String> = []) {
        lock.withLock { caches.removeAll() }
        struct Item {
            let url: URL
            let lastUsedAt: Date
            let startedAt: Date
            let turnOf: UUID?
            let digests: Set<String>
        }
        var items: [Item] = []
        var isWhole = true
        for taskID in taskIDs() {
            for url in jsonFiles(in: turnsFolder(taskID)) {
                guard let record = savedOrRemoved(TurnSnapshotRecord.self, at: url, isWhole: &isWhole) else { continue }
                let digests = record.changes.flatMap { [$0.before.digest, $0.after.digest] }.compactMap(\.self)
                items.append(Item(url: url, lastUsedAt: record.lastUsedAt, startedAt: record.startedAt, turnOf: taskID,
                                  digests: Set(digests)))
            }
            for url in jsonFiles(in: reappliesFolder(taskID)) {
                guard let record = savedOrRemoved(RewindReapplyRecord.self, at: url, isWhole: &isWhole) else { continue }
                let digests = record.entries.flatMap { [$0.beforeRewind.digest, $0.afterRewind.digest] }.compactMap(\.self)
                    + record.turnChanges.flatMap { [$0.change.before.digest, $0.change.after.digest] }.compactMap(\.self)
                items.append(Item(url: url, lastUsedAt: record.lastUsedAt, startedAt: record.createdAt, turnOf: nil,
                                  digests: Set(digests)))
            }
        }
        for url in jsonFiles(in: workspaces) {
            guard let cache = savedOrRemoved(RewindWorkspaceCache.self, at: url, isWhole: &isWhole) else { continue }
            items.append(Item(url: url, lastUsedAt: cache.lastUsedAt, startedAt: cache.savedAt, turnOf: nil,
                              digests: Set(cache.entries.values.map(\.digest))))
        }
        var kept = items.sorted { ($0.lastUsedAt, $0.startedAt) < ($1.lastUsedAt, $1.startedAt) }
        func drop(_ item: Item) {
            let gone = kept.filter { other in
                other.url == item.url
                    || (item.turnOf != nil && other.turnOf == item.turnOf && other.startedAt <= item.startedAt)
            }
            for other in gone { try? fileManager.removeItem(at: other.url) }
            let urls = Set(gone.map(\.url))
            kept.removeAll { urls.contains($0.url) }
        }
        let cutoff = now.addingTimeInterval(-limits.retention)
        for item in kept where item.lastUsedAt < cutoff && kept.contains(where: { $0.url == item.url }) { drop(item) }
        var sizes = blobSizes()
        func total(_ kept: [Item]) -> Int64 {
            Set(kept.flatMap(\.digests)).reduce(0) { $0 + (sizes[$1] ?? 0) }
        }
        var used = total(kept)
        while used > limits.storageCap, let first = kept.first {
            drop(first)
            used = total(kept)
        }
        let referenced = Set(kept.flatMap(\.digests)).union(held)
        for digest in sizes.keys where isWhole && !referenced.contains(digest) {
            try? fileManager.removeItem(at: blobURL(digest))
            sizes[digest] = nil
        }
        for taskID in taskIDs() {
            let folder = tasks.appending(path: taskID.uuidString, directoryHint: .isDirectory)
            if jsonFiles(in: turnsFolder(taskID)).isEmpty, jsonFiles(in: reappliesFolder(taskID)).isEmpty {
                try? fileManager.removeItem(at: folder)
            }
        }
    }

    func blobSizes() -> [String: Int64] {
        var sizes: [String: Int64] = [:]
        for prefix in (try? fileManager.contentsOfDirectory(atPath: blobs.nativePath)) ?? [] {
            let folder = blobs.appending(path: prefix, directoryHint: .isDirectory)
            for name in (try? fileManager.contentsOfDirectory(atPath: folder.nativePath)) ?? [] {
                let size = (try? fileManager.attributesOfItem(atPath: folder.appending(path: name).nativePath)[.size] as? NSNumber)?
                    .int64Value
                sizes[name] = size ?? 0
            }
        }
        return sizes
    }
}
