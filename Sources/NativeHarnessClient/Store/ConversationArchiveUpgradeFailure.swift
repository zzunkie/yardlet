import Foundation

struct ConversationArchiveUpgradeFailure: Codable, Equatable {
    let appVersion: String
    let reason: String
    let bytes: Int64

    static var bundleVersion: String? {
        let info = Bundle.main.infoDictionary ?? [:]
        let parts = ["CFBundleShortVersionString", "CFBundleVersion"].compactMap { info[$0] as? String }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func file(beside archive: URL) -> URL {
        let name = archive.deletingPathExtension().lastPathComponent + "-upgrade.json"
        return archive.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
    }

    static func kept(beside archive: URL) -> Self? {
        (try? StateFile.data(file(beside: archive))).flatMap { $0 }.flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    static func forget(beside archive: URL) {
        let file = file(beside: archive)
        if StateFile.exists(file) { try? StateFile.remove(file) }
    }

    func keep(beside archive: URL) {
        guard let contents = try? JSONEncoder().encode(self) else { return }
        try? StateFile.write(contents, to: Self.file(beside: archive), isPrivate: true)
    }

    func holdsBack(_ version: String?, bytes now: Int64) -> Bool {
        appVersion == version && abs(now - bytes) <= bytes / 10
    }
}
