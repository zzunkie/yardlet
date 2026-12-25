import Foundation

final class RuntimeVersionCache: @unchecked Sendable {
    private struct Entry: Codable, Equatable {
        var stamp: Stamp
        var version: String
    }

    private struct Stamp: Codable, Equatable {
        var size: UInt64
        var modified: Double
        var fileNumber: UInt64
    }

    static let defaultsKey = "runtime.versions"

    private let lock = NSLock()
    private let defaults: UserDefaults?
    private let read: @Sendable (URL) async -> String?
    private var entries: [String: Entry]
    private var reading: [String: Task<String?, Never>] = [:]

    init(defaults: UserDefaults?, read: @escaping @Sendable (URL) async -> String? = RuntimeVersionCache.readVersion) {
        self.defaults = defaults
        self.read = read
        entries = defaults?.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func cachedVersion(of url: URL) -> String? {
        guard let (path, stamp) = Self.stamp(of: url) else { return nil }
        return lock.withLock { entries[path].flatMap { $0.stamp == stamp ? $0.version : nil } }
    }

    func version(of url: URL) async -> String? {
        guard let (path, stamp) = Self.stamp(of: url) else { return nil }
        var known: String?
        let task: Task<String?, Never>? = lock.withLock {
            if let entry = entries[path], entry.stamp == stamp {
                known = entry.version
                return nil
            }
            if let running = reading[path] { return running }
            let read = self.read
            let task = Task { await read(url) }
            reading[path] = task
            return task
        }
        guard let task else { return known }
        let version = await task.value
        lock.withLock {
            reading[path] = nil
            guard let version else { return }
            entries[path] = Entry(stamp: stamp, version: version)
            entries = entries.filter { FileManager.default.fileExists(atPath: $0.key) }
            if let data = try? JSONEncoder().encode(entries) { defaults?.set(data, forKey: Self.defaultsKey) }
        }
        return version
    }

    static func readVersion(_ url: URL) async -> String? {
        let quiet = ["AGY_CLI_DISABLE_AUTO_UPDATE": "true", "DISABLE_AUTOUPDATER": "1", "MUSE_NO_AUTO_UPDATE": "1"]
        let result = await CLIProcess.run(CLICommand(executable: url, arguments: ["--version"], environment: quiet,
                                                     timeout: CLIUpdatePlan.versionTimeout, asAgent: true))
        return result.succeeded ? CLIVersion.parse(result.stdout + "\n" + result.stderr) : nil
    }

    private static func stamp(of url: URL) -> (String, Stamp)? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modified = attributes[.modificationDate] as? Date,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return (path, Stamp(size: size, modified: modified.timeIntervalSince1970, fileNumber: fileNumber))
    }
}
