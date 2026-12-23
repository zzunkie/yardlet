import Foundation

final class CLIRuntimeOverrides: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var launcher: String
        var installed: String
        var target: String
        var failedVersion: String
        var version: String
    }

    static let shared = CLIRuntimeOverrides(defaults: .yardlet)
    static let defaultsKey = "cliUpdate.runtimeOverrides"

    private let lock = NSLock()
    private let defaults: UserDefaults?
    private var entries: [String: Entry]

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        entries = defaults?.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func entry(for harness: HarnessKind) -> Entry? {
        lock.withLock { entries[harness.rawValue] }
    }

    func set(_ entry: Entry?, for harness: HarnessKind) {
        lock.withLock {
            entries[harness.rawValue] = entry
            persist()
        }
    }

    func removeAll() {
        lock.withLock {
            entries = [:]
            persist()
        }
    }

    func executable(for harness: HarnessKind, requested: URL) -> URL {
        guard let entry = entry(for: harness),
              ExecutableLookup.current.isProgram(URL(filePath: entry.target)) else { return requested }
        let standardized = requested.standardizedFileURL
        let path = standardized.path(percentEncoded: false)
        guard path == entry.launcher
            || standardized.resolvingSymlinksInPath().path(percentEncoded: false) == entry.installed else { return requested }
        return URL(filePath: entry.target)
    }

    static let copiesFolderName = "cli-previous"

    static func isYardletCopy(_ url: URL) -> Bool {
        url.standardizedFileURL.path(percentEncoded: false)
            .contains("/\(YardletProduct.storageDirectoryName)/\(copiesFolderName)/")
    }

    private func persist() {
        guard let defaults else { return }
        if entries.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
