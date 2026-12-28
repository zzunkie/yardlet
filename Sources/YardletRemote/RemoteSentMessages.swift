import Foundation

struct RemoteSentMessages {
    struct Key: Hashable, Sendable {
        var device: String
        var task: String
        var message: String

        static func start(_ message: String, device: String) -> Key { Key(device: device, task: "createTask", message: message) }

        static func fork(of task: String, _ message: String, device: String) -> Key {
            Key(device: device, task: "forkTask:" + task, message: message)
        }
    }

    private struct Sent {
        var at: Date
        var made: String?
    }

    private struct Entry: Codable {
        var device: String
        var task: String
        var message: String
        var at: Date
        var made: String?
    }

    private struct File: Codable {
        var messages: [Entry]
    }

    static let lifetime: TimeInterval = 24 * 60 * 60
    static let maxEntries = 10_000

    let fileURL: URL?
    private var sent: [Key: Sent] = [:]
    private var loaded = false

    init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    mutating func contains(_ key: Key, now: Date) -> Bool {
        found(key, now: now) != nil
    }

    mutating func made(by key: Key, now: Date) -> String? {
        found(key, now: now)?.made
    }

    private mutating func found(_ key: Key, now: Date) -> Sent? {
        load(now: now)
        guard let found = sent[key], now.timeIntervalSince(found.at) < Self.lifetime else { return nil }
        return found
    }

    mutating func record(_ key: Key, made: String? = nil, now: Date) {
        load(now: now)
        sent[key] = Sent(at: now, made: made)
        prune(now: now)
        save()
    }

    private mutating func load(now: Date) {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? KeptFile.read(fileURL),
              let file = try? JSONDecoder.remoteSentMessages.decode(File.self, from: data) else { return }
        for entry in file.messages {
            let key = Key(device: entry.device, task: entry.task, message: entry.message)
            if entry.at > sent[key]?.at ?? .distantPast { sent[key] = Sent(at: entry.at, made: entry.made) }
        }
        let before = sent.count
        prune(now: now)
        if sent.count != before { save() }
    }

    private mutating func prune(now: Date) {
        sent = sent.filter { now.timeIntervalSince($0.value.at) < Self.lifetime }
        guard sent.count > Self.maxEntries else { return }
        let kept = sent.sorted { $0.value.at > $1.value.at }.prefix(Self.maxEntries)
        sent = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    private func save() {
        guard let fileURL else { return }
        let entries = sent.map { Entry(device: $0.key.device, task: $0.key.task, message: $0.key.message, at: $0.value.at,
                                       made: $0.value.made) }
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
