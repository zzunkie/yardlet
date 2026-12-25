import Foundation

final class TaskCoordinationLog: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var event: String
        var task: String
        var harness: String?
        var reason: String?
        var status: String?
    }

    private struct Line: Encodable {
        let time: String
        let entry: Entry
        func encode(to encoder: any Encoder) throws {
            try entry.encode(to: encoder)
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(time, forKey: .time)
        }
        enum Key: String, CodingKey { case time }
    }

    static let limit = 512 * 1024

    private let lock = NSLock()
    private var file: URL?
    private let queue = DispatchQueue(label: "app.yardlet.task-coordination-log", qos: .utility)

    var fileURL: URL? {
        get { lock.withLock { file } }
        set { lock.withLock { file = newValue } }
    }

    func record(_ entry: Entry, at date: Date = Date()) {
        guard let file = fileURL else { return }
        queue.async {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard var data = try? encoder.encode(Line(time: ISO8601DateFormatter().string(from: date), entry: entry))
            else { return }
            data.append(0x0A)
            Self.append(data, to: file)
        }
    }

    func flush() {
        queue.sync {}
    }

    static func append(_ data: Data, to file: URL) {
        let manager = FileManager.default
        let path = file.path(percentEncoded: false)
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
        let size = (try? manager.attributesOfItem(atPath: path))?[.size] as? Int ?? 0
        if size + data.count > limit, var kept = try? Data(contentsOf: file) {
            kept = Data(kept.suffix(limit / 2))
            if let line = kept.firstIndex(of: 0x0A) { kept = Data(kept[kept.index(after: line)...]) }
            kept.append(data)
            try? StateFile.write(kept, to: file, isPrivate: true)
        } else if StateFile.exists(file) {
            guard let handle = try? StateFile.patiently({ try FileHandle(forWritingTo: file) }) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? StateFile.write(data, to: file, isPrivate: true)
        }
    }
}
