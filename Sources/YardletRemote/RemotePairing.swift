import Crypto
import Foundation
#if canImport(Security)
import Security
#endif

public enum RemoteRandom {
    public static func bytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        #if canImport(Security)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess { return bytes }
        #endif
        var generator = SystemRandomNumberGenerator()
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max, using: &generator) }
        return bytes
    }
}

public enum RemoteDigest {
    public static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct RemotePairingTicket: Equatable, Sendable {
    public var secret: Data
    public var expiresAt: Date
    public var isSingleUse: Bool
    public var pairedKey: Data?

    public static let lifetime: TimeInterval = 5 * 60

    public init(secret: Data = Data(RemoteRandom.bytes(32)), expiresAt: Date, isSingleUse: Bool = true) {
        self.secret = secret
        self.expiresAt = expiresAt
        self.isSingleUse = isSingleUse
    }
}

public struct RemoteSecurePairingURL: Equatable, Sendable {
    public var macKey: Data
    public var secret: Data
    public var name: String
    public var hosts: [String]
    public var relayURL: String?
    public var room: String?
    public var alternateRelayURL: String?

    public init(macKey: Data, secret: Data, name: String, hosts: [String], relayURL: String? = nil, room: String? = nil,
                alternateRelayURL: String? = nil) {
        self.macKey = macKey
        self.secret = secret
        self.name = name
        self.hosts = hosts
        self.relayURL = relayURL
        self.room = room
        self.alternateRelayURL = alternateRelayURL
    }

    public var url: URL? {
        var components = URLComponents()
        components.scheme = RemoteProtocol.pairingScheme
        components.host = "pair"
        var items = [
            URLQueryItem(name: "v", value: String(RemoteProtocol.secureVersion)),
            URLQueryItem(name: "k", value: RemoteEncoding.base64url(macKey)),
            URLQueryItem(name: "s", value: RemoteEncoding.base64url(secret)),
            URLQueryItem(name: "n", value: name)
        ]
        items += hosts.map { URLQueryItem(name: "h", value: $0) }
        if let relayURL, let room {
            items += [URLQueryItem(name: "r", value: relayURL), URLQueryItem(name: "i", value: room)]
            if let alternateRelayURL { items.append(URLQueryItem(name: "a", value: alternateRelayURL)) }
        }
        components.queryItems = items
        return components.url
    }

    public static let maxNameLength = 64

    public static func parse(_ url: URL) -> RemoteSecurePairingURL? {
        guard url.scheme == RemoteProtocol.pairingScheme, url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.first(where: { $0.name == "v" })?.value == String(RemoteProtocol.secureVersion),
              let key = items.first(where: { $0.name == "k" })?.value.flatMap(RemoteEncoding.data(base64url:)), key.count == 32,
              let secret = items.first(where: { $0.name == "s" })?.value.flatMap(RemoteEncoding.data(base64url:)),
              secret.count == 32 else { return nil }
        let relay = items.first { $0.name == "r" }?.value
        let room = items.first { $0.name == "i" }?.value
        if relay != nil, let room, !isRoom(room) { return nil }
        let hasRelay = relay != nil && room != nil
        let hosts = items.filter { $0.name == "h" }.compactMap(\.value).filter(isHostPort)
        let name = String((items.first { $0.name == "n" }?.value ?? "Mac").prefix(maxNameLength))
        return RemoteSecurePairingURL(macKey: key, secret: secret, name: name,
                                      hosts: Array(hosts.prefix(RemoteSavedHost.maxDirectAddresses)),
                                      relayURL: hasRelay ? relay : nil, room: hasRelay ? room : nil,
                                      alternateRelayURL: hasRelay ? items.first { $0.name == "a" }?.value : nil)
    }

    static func isHostPort(_ text: String) -> Bool {
        guard let colon = text.lastIndex(of: ":"), let port = Int(text[text.index(after: colon)...]),
              (1...65535).contains(port), text[text.index(after: colon)...].allSatisfy(\.isASCII) else { return false }
        let host = text[..<colon]
        guard !host.isEmpty, host.count <= 255 else { return false }
        if host.first == "[" {
            let inner = host.dropFirst().dropLast()
            return host.last == "]" && !inner.isEmpty && inner.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
        }
        return host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }

    static func isRoom(_ text: String) -> Bool {
        (1...128).contains(text.count)
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

public enum RemoteLinkCode {
    public static let nonceLength = 32

    public static func commitment(phoneKey: Data, nonce: Data) -> Data {
        Data(SHA256.hash(data: Data("yardlet-link-commit/2".utf8) + phoneKey + nonce))
    }

    public static func code(macKey: Data, phoneKey: Data, macNonce: Data, phoneNonce: Data) -> String {
        let digest = Array(SHA256.hash(data: Data("yardlet-link/2".utf8) + macKey + phoneKey + macNonce + phoneNonce))
        let value = UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16 | UInt32(digest[2]) << 8 | UInt32(digest[3])
        return String(format: "%06u", value % 1_000_000)
    }
}

public struct RemotePushRegistration: Codable, Equatable, Sendable {
    public var provider: String
    public var token: String
    public var key: String

    public init(provider: String, token: String, key: String) {
        self.provider = provider
        self.token = token
        self.key = key
    }
}

public enum RemoteDevicePermission: String, Codable, CaseIterable, Hashable, Sendable {
    case terminal, fileWrites, settings
    case mailCalendar
}

public struct RemoteDevicePermissions: Codable, Equatable, Sendable {
    public enum Tier: Equatable, Sendable { case full, basic, restricted }

    public var fullAccess: Bool {
        didSet { if fullAccess { granted = Set(RemoteDevicePermission.allCases) } }
    }
    private var granted: Set<RemoteDevicePermission>

    public init(terminal: Bool = false, fileWrites: Bool = false, settings: Bool = false, mailCalendar: Bool = false) {
        fullAccess = false
        granted = []
        self.terminal = terminal
        self.fileWrites = fileWrites
        self.settings = settings
        self.mailCalendar = mailCalendar
    }

    public static var full: RemoteDevicePermissions {
        var permissions = RemoteDevicePermissions()
        permissions.fullAccess = true
        return permissions
    }

    public var tier: Tier {
        if fullAccess { return .full }
        return granted.isEmpty ? .basic : .restricted
    }

    public var terminal: Bool {
        get { self[.terminal] }
        set { self[.terminal] = newValue }
    }

    public var fileWrites: Bool {
        get { self[.fileWrites] }
        set { self[.fileWrites] = newValue }
    }

    public var settings: Bool {
        get { self[.settings] }
        set { self[.settings] = newValue }
    }

    public var mailCalendar: Bool {
        get { self[.mailCalendar] }
        set { self[.mailCalendar] = newValue }
    }

    private enum CodingKeys: String, CodingKey { case terminal, fileWrites, settings, mailCalendar, fullAccess }

    private static func key(_ permission: RemoteDevicePermission) -> CodingKeys {
        switch permission {
        case .terminal: .terminal
        case .fileWrites: .fileWrites
        case .settings: .settings
        case .mailCalendar: .mailCalendar
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fullAccess = false
        granted = []
        for permission in RemoteDevicePermission.allCases
        where try values.decodeIfPresent(Bool.self, forKey: Self.key(permission)) == true {
            granted.insert(permission)
        }
        if try values.decodeIfPresent(Bool.self, forKey: .fullAccess) == true {
            fullAccess = true
            granted = Set(RemoteDevicePermission.allCases)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        for permission in RemoteDevicePermission.allCases {
            try values.encode(self[permission], forKey: Self.key(permission))
        }
        if fullAccess { try values.encode(true, forKey: .fullAccess) }
    }

    public subscript(_ permission: RemoteDevicePermission) -> Bool {
        get { fullAccess || granted.contains(permission) }
        set {
            guard newValue != self[permission] else { return }
            if newValue {
                granted.insert(permission)
            } else {
                fullAccess = false
                granted.remove(permission)
            }
        }
    }
}

public struct RemoteDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var publicKey: String
    public var platform: String?
    public var push: RemotePushRegistration?
    public var permissions: RemoteDevicePermissions?
    public var createdAt: Date
    public var lastSeenAt: Date?

    public init(id: String = UUID().uuidString, name: String, publicKey: String, platform: String? = nil, createdAt: Date,
                lastSeenAt: Date? = nil, permissions: RemoteDevicePermissions? = nil) {
        self.id = id
        self.name = name
        self.publicKey = publicKey
        self.platform = platform
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
        self.permissions = permissions
    }
}

public actor RemoteDeviceStore {
    private struct File: Codable {
        var version = 2
        var devices: [RemoteDevice]
    }

    private struct StoredDevice: Decodable {
        let device: RemoteDevice?

        init(from decoder: Decoder) throws {
            device = try? RemoteDevice(from: decoder)
        }
    }

    private struct StoredFile: Decodable {
        var version: Int?
        var devices: [StoredDevice]
    }

    let fileURL: URL?
    private let recoveryFileURL: URL?
    private let beforePermissionCommit: (@Sendable () -> Void)?
    private let beforePermissionWrite: (@Sendable () async -> Void)?
    private var recoveryDenials: Set<RemotePermissionKey> = []
    private var durableRecoveryDenials: Set<RemotePermissionKey> = []
    private struct RecoveryFile: Codable {
        var version = 1
        var denied: [RemotePermissionKey]
    }
    private var devices: [RemoteDevice]
    private var persistedPermissions: [String: RemoteDevicePermissions] = [:]
    private var permissionSnapshot: RemotePermissionSnapshot?
    private let seenWriteInterval: TimeInterval = 60

    public init(fileURL: URL?, devices seeded: [RemoteDevice] = [], recoveryFileURL: URL? = nil,
                beforePermissionWrite: (@Sendable () async -> Void)? = nil,
                beforePermissionCommit: (@Sendable () -> Void)? = nil) {
        self.fileURL = fileURL
        self.beforePermissionWrite = beforePermissionWrite
        self.beforePermissionCommit = beforePermissionCommit
        self.recoveryFileURL = recoveryFileURL ?? fileURL?.deletingLastPathComponent().appendingPathComponent("permission-denials.json")
        if let fileURL, let data = try? KeptFile.read(fileURL) {
            if let file = try? JSONDecoder.remoteDates.decode(StoredFile.self, from: data) {
                let kept = file.devices.compactMap(\.device)
                devices = kept
                if kept.count != file.devices.count {
                    if (file.version ?? 1) > 1 { KeptFile.setAside(fileURL) }
                    Self.write(kept, to: fileURL)
                }
            } else {
                KeptFile.setAside(fileURL)
                RemoteLog.notice("Remote: the list of paired devices could not be read; a copy is kept next to it")
                devices = seeded
            }
        } else {
            devices = seeded
        }
        persistedPermissions = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0.permissions ?? RemoteDevicePermissions()) })
        if let journal = self.recoveryFileURL {
            let data = try? KeptFile.read(journal)
            let attributes = try? FileManager.default.attributesOfItem(atPath: journal.path)
            if attributes == nil, !KeptFile.exists(journal) {
                recoveryDenials = []
            } else if attributes?[.type] as? FileAttributeType == .typeRegular, let data,
                      let saved = try? JSONDecoder().decode(RecoveryFile.self, from: data), saved.version == 1 {
                let known = Set(devices.map(\.id))
                recoveryDenials = Set(saved.denied.filter { known.contains($0.deviceID) })
                durableRecoveryDenials = recoveryDenials
            } else {
                recoveryDenials = Set(devices.flatMap { device in
                    RemoteDevicePermission.allCases.map { RemotePermissionKey(deviceID: device.id, permission: $0) }
                })
            }
        }
        for index in devices.indices {
            for key in recoveryDenials where key.deviceID == devices[index].id {
                if devices[index].permissions == nil { devices[index].permissions = RemoteDevicePermissions() }
                devices[index].permissions?[key.permission] = false
            }
        }
    }

    public func all() -> [RemoteDevice] { devices }

    public func authenticate(publicKey: Data, name: String?, now: Date = Date()) -> RemoteDevice? {
        let key = RemoteEncoding.base64url(publicKey)
        guard let index = devices.firstIndex(where: { $0.publicKey == key }) else { return nil }
        if let name, !name.isEmpty, devices[index].name != name { devices[index].name = name }
        markSeen(at: index, now: now, force: true)
        return devices[index]
    }

    public func addSecure(name: String, publicKey: Data, platform: String?, now: Date = Date()) -> RemoteDevice {
        if let device = authenticate(publicKey: publicKey, name: name, now: now) { return device }
        let device = RemoteDevice(name: name.isEmpty ? "Phone" : name, publicKey: RemoteEncoding.base64url(publicKey),
                                  platform: platform, createdAt: now, lastSeenAt: now)
        devices.append(device)
        save()
        return device
    }

    public func device(_ id: String) -> RemoteDevice? {
        devices.first { $0.id == id }
    }

    public func device(publicKey: Data) -> RemoteDevice? {
        let key = RemoteEncoding.base64url(publicKey)
        return devices.first { $0.publicKey == key }
    }

    func permissionBootstrap(_ snapshot: RemotePermissionSnapshot) -> RemotePermissionBootstrap {
        permissionSnapshot = snapshot
        return RemotePermissionBootstrap(devices: devices, recovery: recoveryState())
    }

    func persistPermissionWrite(_ operation: RemotePermissionWrite) async -> RemotePermissionWriteResult {
        await beforePermissionWrite?()
        guard let snapshot = permissionSnapshot else { return result(false) }
        return persistPermissions(snapshot.read(), operation: operation)
    }

    private func maskDeniedPermissions(_ desired: [String: RemoteDevicePermissions]) {
        for index in devices.indices {
            let id = devices[index].id
            var permissions = devices[index].permissions ?? RemoteDevicePermissions()
            for permission in RemoteDevicePermission.allCases {
                let key = RemotePermissionKey(deviceID: id, permission: permission)
                if desired[id]?[permission] == false || recoveryDenials.contains(key) {
                    permissions[permission] = false
                    if persistedPermissions[id]?[permission] == true { recoveryDenials.insert(key) }
                }
            }
            if desired[id]?.fullAccess == false { permissions.fullAccess = false }
            if devices[index].permissions != nil || permissions != RemoteDevicePermissions() {
                devices[index].permissions = permissions
            }
        }
    }

    private func persistPermissions(_ desired: [String: RemoteDevicePermissions], operation: RemotePermissionWrite) -> RemotePermissionWriteResult {
        maskDeniedPermissions(desired)
        var updated = devices
        var registeredID: String?
        var identityChange = false
        switch operation {
        case .save: break
        case let .register(replacement):
            identityChange = true
            registeredID = replacement.id
            if let index = updated.firstIndex(where: { $0.publicKey == replacement.publicKey }) {
                guard updated[index].id == replacement.id else { return result(false) }
                if !replacement.name.isEmpty,
                   (replacement.lastSeenAt ?? .distantPast) >= (updated[index].lastSeenAt ?? .distantPast) {
                    updated[index].name = replacement.name
                }
                updated[index].lastSeenAt = max(updated[index].lastSeenAt ?? .distantPast, replacement.lastSeenAt ?? .distantPast)
            } else {
                updated.append(replacement)
            }
        case let .remove(id):
            identityChange = true
            updated.removeAll { $0.id == id }
        }
        for index in updated.indices {
            updated[index].permissions = desired[updated[index].id] ?? RemoteDevicePermissions()
        }
        var fence = recoveryDenials
        for device in updated {
            for permission in RemoteDevicePermission.allCases where device.permissions?[permission] == true
                && devices.first(where: { $0.id == device.id })?.permissions?[permission] != true {
                fence.insert(RemotePermissionKey(deviceID: device.id, permission: permission))
            }
        }
        let grantsFullAccess = updated.contains { device in
            device.permissions?.fullAccess == true
                && devices.first(where: { $0.id == device.id })?.permissions?.fullAccess != true
        }
        let hasNewGrants = grantsFullAccess || fence.contains { desired[$0.deviceID]?[$0.permission] == true }
        let fenced = writeRecovery(fence)
        if hasNewGrants && !fenced { return result(false) }
        beforePermissionCommit?()
        let beforeCommit = permissionSnapshot?.read() ?? desired
        for index in updated.indices {
            for permission in RemoteDevicePermission.allCases where beforeCommit[updated[index].id]?[permission] != true {
                updated[index].permissions?[permission] = false
            }
            if beforeCommit[updated[index].id]?.fullAccess != true { updated[index].permissions?.fullAccess = false }
        }
        do { try Self.writeChecked(updated, to: fileURL) }
        catch {
            maskDeniedPermissions(permissionSnapshot?.read() ?? desired)
            _ = writeRecovery(recoveryDenials.union(fence))
            return result(false)
        }
        persistedPermissions = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0.permissions ?? RemoteDevicePermissions()) })
        devices = updated
        recoveryDenials = []
        maskDeniedPermissions(permissionSnapshot?.read() ?? desired)
        let cleared = writeRecovery(recoveryDenials)
        if !cleared {
            let known = Set(devices.map(\.id))
            recoveryDenials.formUnion(fence.filter { known.contains($0.deviceID) })
        }
        maskDeniedPermissions(permissionSnapshot?.read() ?? desired)
        if cleared && recoveryDenials != durableRecoveryDenials { _ = writeRecovery(recoveryDenials) }
        let registered = registeredID.flatMap { id in devices.first { $0.id == id } }
        return result(identityChange || cleared || !hasNewGrants, device: registered)
    }

    private func writeRecovery(_ denied: Set<RemotePermissionKey>) -> Bool {
        do {
            if let recoveryFileURL {
                let sorted = denied.sorted {
                    $0.deviceID == $1.deviceID ? $0.permission.rawValue < $1.permission.rawValue : $0.deviceID < $1.deviceID
                }
                let data = try JSONEncoder().encode(RecoveryFile(denied: sorted))
                try RemotePrivateFile.write(data, to: recoveryFileURL)
            }
            durableRecoveryDenials = denied
            return true
        } catch { return false }
    }

    private func recoveryState() -> RemotePermissionRecoveryState {
        let known = Set(devices.map(\.id))
        recoveryDenials = recoveryDenials.filter { known.contains($0.deviceID) }
        let unsafe = recoveryDenials.filter { key in
            !durableRecoveryDenials.contains(key)
                && persistedPermissions[key.deviceID]?[key.permission] == true
        }
        return RemotePermissionRecoveryState(unsavedDeniedPermissions: recoveryDenials,
                                             unsafeDeniedPermissions: Set(unsafe))
    }

    private func result(_ succeeded: Bool, device: RemoteDevice? = nil) -> RemotePermissionWriteResult {
        RemotePermissionWriteResult(succeeded: succeeded, device: device, recovery: recoveryState())
    }

    public func setPush(_ id: String, provider: String, token: String) -> Data? {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return nil }
        let key = devices[index].push.flatMap { RemoteEncoding.data(base64url: $0.key) } ?? RemotePushSeal.newKey()
        devices[index].push = RemotePushRegistration(provider: provider, token: token, key: RemoteEncoding.base64url(key))
        save()
        return key
    }

    public func clearPush(_ id: String) {
        guard let index = devices.firstIndex(where: { $0.id == id }), devices[index].push != nil else { return }
        devices[index].push = nil
        save()
    }

    public func dropPushToken(_ token: String) {
        guard let index = devices.firstIndex(where: { $0.push?.token == token }) else { return }
        devices[index].push = nil
        save()
    }

    public func seen(_ id: String, now: Date = Date()) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        markSeen(at: index, now: now, force: false)
    }

    @discardableResult
    public func remove(_ id: String) throws -> Bool {
        let updated = devices.filter { $0.id != id }
        guard updated.count != devices.count else { return false }
        try Self.writeChecked(updated, to: fileURL)
        devices = updated
        return true
    }

    private func markSeen(at index: Int, now: Date, force: Bool) {
        if !force, let last = devices[index].lastSeenAt, now.timeIntervalSince(last) < seenWriteInterval { return }
        devices[index].lastSeenAt = now
        save()
    }

    private func save() {
        maskDeniedPermissions(permissionSnapshot?.read() ?? [:])
        if !recoveryDenials.isEmpty { _ = writeRecovery(recoveryDenials) }
        do {
            try Self.writeChecked(devices, to: fileURL)
            persistedPermissions = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0.permissions ?? RemoteDevicePermissions()) })
        } catch {  }
        maskDeniedPermissions(permissionSnapshot?.read() ?? [:])
        if recoveryDenials != durableRecoveryDenials { _ = writeRecovery(recoveryDenials) }
    }

    private static func write(_ devices: [RemoteDevice], to fileURL: URL?) {
        try? writeChecked(devices, to: fileURL)
    }

    private static func writeChecked(_ devices: [RemoteDevice], to fileURL: URL?) throws {
        guard let fileURL else { return }
        try RemotePrivateFile.write(JSONEncoder.remoteDates.encode(File(devices: devices)), to: fileURL)
    }

}

extension JSONEncoder {
    static var remoteDates: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }
}

extension JSONDecoder {
    static var remoteDates: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
