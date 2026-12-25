import Foundation

public struct RemoteSavedHost: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var hostKey: String
    public var direct: [String]
    public var relayURL: String?
    public var room: String?
    public var alternateRelayURL: String?
    public var deviceID: String?
    public var pairedAt: Date
    public var lastConnectedAt: Date?
    public var fullConversation: Bool?
    public var autoConnect: Bool?

    public var connectsAutomatically: Bool { autoConnect != false }

    public init(id: String = UUID().uuidString, name: String, hostKey: Data, direct: [String], relayURL: String? = nil,
                room: String? = nil, alternateRelayURL: String? = nil, deviceID: String? = nil, pairedAt: Date = Date(),
                lastConnectedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.hostKey = RemoteEncoding.base64url(hostKey)
        self.direct = direct
        self.relayURL = relayURL
        self.room = room
        self.alternateRelayURL = alternateRelayURL
        self.deviceID = deviceID
        self.pairedAt = pairedAt
        self.lastConnectedAt = lastConnectedAt
    }

    public var target: RemoteHostTarget? {
        guard let key = RemoteEncoding.data(base64url: hostKey), key.count == 32 else { return nil }
        return RemoteHostTarget(hostKey: key, direct: direct, relayURL: relayURL, room: room, alternateRelayURL: alternateRelayURL)
    }

    public static let maxDirectAddresses = 8

    public mutating func update(from reply: RemoteHandshakeReply, at now: Date = Date()) {
        if let name = reply.server?.name, !name.isEmpty { self.name = name }
        let latest = reply.direct ?? []
        direct = Array((latest + direct.filter { !latest.contains($0) }).prefix(Self.maxDirectAddresses))
        relayURL = reply.relay?.url
        room = reply.relay?.room
        alternateRelayURL = reply.relay?.alternate
        if let deviceID = reply.deviceId { self.deviceID = deviceID }
        lastConnectedAt = now
    }

    public mutating func updateLinked(from reply: RemoteHandshakeReply, relay: URL, room: String) {
        if let name = reply.server?.name, !name.isEmpty { self.name = name }
        if let answered = reply.relay, answered.room == room, Self.isSameServer(answered.url, relay) {
            alternateRelayURL = answered.alternate
        } else if self.room != room || !Self.isSameServer(relayURL, relay) {
            alternateRelayURL = nil
        }
        relayURL = relay.absoluteString
        self.room = room
        deviceID = reply.deviceId
    }

    private static func isSameServer(_ address: String?, _ relay: URL) -> Bool {
        guard let url = address.flatMap(URL.init(string:)), let host = url.host?.lowercased() else { return false }
        return host == relay.host?.lowercased() && url.port == relay.port
    }
}

public final class RemoteHostStore: @unchecked Sendable {
    public enum FileEvent: Equatable, Sendable {
        case unreadable
        case saved(Bool)
    }

    private struct File: Codable {
        var version = 1
        var hosts: [RemoteSavedHost]
    }

    private let lock = NSLock()
    private let fileURL: URL?
    private let onFile: (@Sendable (FileEvent) -> Void)?
    private var hosts: [RemoteSavedHost] = []

    public init(fileURL: URL?, onFile: (@Sendable (FileEvent) -> Void)? = nil) {
        self.fileURL = fileURL
        self.onFile = onFile
        guard let fileURL else { return }
        do {
            hosts = try JSONDecoder.remoteDates.decode(File.self, from: Data(contentsOf: fileURL)).hosts
        } catch CocoaError.fileReadNoSuchFile {
        } catch {
            Self.keepAside(fileURL)
            onFile?(.unreadable)
        }
    }

    private static func keepAside(_ file: URL) {
        let manager = FileManager.default
        let written = (try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        let name = "\(file.deletingPathExtension().lastPathComponent)-unreadable-\(Int((written ?? Date()).timeIntervalSince1970))"
        let aside = file.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(file.pathExtension)
        guard !manager.fileExists(atPath: aside.path) else { return }
        do { try manager.copyItem(at: file, to: aside) } catch { try? manager.moveItem(at: file, to: aside) }
    }

    public func all() -> [RemoteSavedHost] {
        lock.withLock { hosts }
    }

    public func host(_ id: String) -> RemoteSavedHost? {
        lock.withLock { hosts.first { $0.id == id } }
    }

    public func host(key: Data) -> RemoteSavedHost? {
        let key = RemoteEncoding.base64url(key)
        return lock.withLock { hosts.first { $0.hostKey == key } }
    }

    public func save(_ host: RemoteSavedHost) {
        lock.withLock {
            if let index = hosts.firstIndex(where: { $0.id == host.id }) {
                hosts[index] = host
            } else {
                hosts.append(host)
            }
            write()
        }
    }

    public func remove(_ id: String) {
        lock.withLock {
            hosts.removeAll { $0.id == id }
            write()
        }
    }

    private func write() {
        guard let fileURL else { return }
        let manager = FileManager.default
        var saved = true
        do {
            if hosts.isEmpty {
                if manager.fileExists(atPath: fileURL.path) { try manager.removeItem(at: fileURL) }
            } else {
                try RemotePrivateFile.write(JSONEncoder.remoteDates.encode(File(hosts: hosts)), to: fileURL)
            }
        } catch {
            saved = false
        }
        onFile?(.saved(saved))
    }
}

public protocol RemoteClientKeyStoring: Sendable {
    func load(hostID: String) -> RemoteKeyPair?
    func save(_ key: RemoteKeyPair, hostID: String)
    func delete(hostID: String)
}

public final class RemoteMemoryClientKeys: RemoteClientKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: RemoteKeyPair] = [:]

    public init() {}

    public func load(hostID: String) -> RemoteKeyPair? { lock.withLock { keys[hostID] } }
    public func save(_ key: RemoteKeyPair, hostID: String) { lock.withLock { keys[hostID] = key } }
    public func delete(hostID: String) { _ = lock.withLock { keys.removeValue(forKey: hostID) } }
}
