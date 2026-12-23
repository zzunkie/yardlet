import Foundation

struct AntigravitySchemaCopies: Sendable {
    let directory: URL
    let table: any ProcessTableReading
    let executableNames: Set<String>

    static var live: AntigravitySchemaCopies {
        AntigravitySchemaCopies(
            directory: AntigravityConversationStore.live.root.appending(path: "mcp", directoryHint: .isDirectory),
            table: LiveProcessTable(),
            executableNames: ["agy"])
    }

    func counting(_ executableURL: URL) -> AntigravitySchemaCopies {
        counting([executableURL])
    }

    func counting(_ executableURLs: some Sequence<URL>) -> AntigravitySchemaCopies {
        let names = executableURLs.flatMap { [$0.lastPathComponent, $0.resolvingSymlinksInPath().lastPathComponent] }
            .map { $0.lowercased().hasSuffix(".exe") ? String($0.dropLast(4)) : $0 }
        return AntigravitySchemaCopies(directory: directory, table: table,
                                       executableNames: executableNames.union(names.filter { !$0.isEmpty }))
    }

    static func isCopy(named name: String) -> Bool {
        let prefix = "yardlet_"
        guard name.hasPrefix(prefix) else { return false }
        let digits = name.dropFirst(prefix.count)
        return [8, 16, 64].contains(digits.count) && digits.allSatisfy { "0123456789abcdef".contains($0) }
    }

    @discardableResult
    func removeUnused(fileManager: FileManager = .default) -> [String] {
        guard let start = oldestRunningAgentStart() else { return [] }
        return Self.removeCopies(in: directory, writtenBefore: start, fileManager: fileManager)
    }

    func oldestRunningAgentStart() -> Date? {
        let entries = table.entries()
        let own = ProcessInfo.processInfo.processIdentifier
        guard entries.contains(where: { $0.processID == own }) else { return nil }
        let starts = entries.compactMap { entry -> Int64? in
            guard let name = table.name(of: entry.processID), executableNames.contains(name) else { return nil }
            return entry.startMicroseconds
        }
        guard let oldest = starts.min() else { return .distantFuture }
        return Date(timeIntervalSince1970: TimeInterval(oldest) / 1_000_000)
    }

    static func removeCopies(in directory: URL, writtenBefore cutoff: Date, fileManager: FileManager = .default) -> [String] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else {
            return []
        }
        var removed: [String] = []
        for name in names.sorted() where isCopy(named: name) {
            let folder = directory.appending(path: name, directoryHint: .isDirectory)
            guard let written = lastWrite(of: folder, fileManager: fileManager), written < cutoff else { continue }
            do {
                try fileManager.removeItem(at: folder)
                removed.append(name)
            } catch {
                NSLog("Yardlet could not remove Antigravity's schema copy %@: %@", name, error.localizedDescription)
            }
        }
        return removed
    }

    private static func lastWrite(of folder: URL, fileManager: FileManager) -> Date? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let values = try? folder.resourceValues(forKeys: keys),
              values.isDirectory == true, values.isSymbolicLink != true,
              var newest = values.contentModificationDate,
              let files = try? fileManager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        for file in files {
            guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { return nil }
            newest = max(newest, date)
        }
        return newest
    }
}

extension AntigravitySchemaCopies {
    private static let queue = SweepQueue()

    @discardableResult
    func sweep(after ended: Task<Void, Never>? = nil) -> Task<Void, Never> {
        Self.queue.append { [self] in
            await ended?.value
            removeUnused()
        }
    }

    static func waitForSweeps() async {
        await queue.last?.value
    }
}

private final class SweepQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var tail: Task<Void, Never>?

    func append(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        lock.withLock {
            let previous = tail
            let task = Task.detached(priority: .utility) {
                await previous?.value
                await work()
            }
            tail = task
            return task
        }
    }

    var last: Task<Void, Never>? {
        lock.withLock { tail }
    }
}
