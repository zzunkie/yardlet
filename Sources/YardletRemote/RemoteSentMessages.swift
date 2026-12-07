import Foundation

struct RemoteSentMessages {
    struct Key: Hashable, Sendable {
        var device: String
        var task: String
        var message: String
    }

    private struct Entry: Codable {
        var device: String
        var task: String
        var message: String
        var at: Date
    }

    private struct File: Codable {
        var messages: [Entry]
    }

    static let lifetime: TimeInterval = 24 * 60 * 60
    static let maxEntries = 10_000

    let fileURL: URL?
    private var sent: [Key: Date] = [:]
    private var loaded = false

    init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    mutating func contains(_ key: Key, now: Date) -> Bool {
        load(now: now)
        guard let at = sent[key] else { return false }
        return now.timeIntervalSince(at) < Self.lifetime
    }

    mutating func record(_ key: Key, now: Date) {
        load(now: now)
        sent[key] = now
        prune(now: now)
        save()
    }

    private mutating func load(now: Date) {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder.remoteSentMessages.decode(File.self, from: data) else { return }
        for entry in file.messages {
            let key = Key(device: entry.device, task: entry.task, message: entry.message)
            sent[key] = max(sent[key] ?? .distantPast, entry.at)
        }
        let before = sent.count
        prune(now: now)
        if sent.count != before { save() }
    }

    private mutating func prune(now: Date) {
        sent = sent.filter { now.timeIntervalSince($0.value) < Self.lifetime }
        guard sent.count > Self.maxEntries else { return }
        let kept = sent.sorted { $0.value > $1.value }.prefix(Self.maxEntries)
        sent = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    private func save() {
        guard let fileURL else { return }
        let entries = sent.map { Entry(device: $0.key.device, task: $0.key.task, message: $0.key.message, at: $0.value) }
            .sorted { $0.at < $1.at }
        do {
            try RemotePrivateFile.write(JSONEncoder.remoteSentMessages.encode(File(messages: entries)), to: fileURL)
        } catch {
            RemoteLog.notice("Remote: could not save the sent message IDs: \(error.localizedDescription)")
        }
    }
}

private extension JSONEncoder {
    static var remoteSentMessages: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
}

private extension JSONDecoder {
    static var remoteSentMessages: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}
