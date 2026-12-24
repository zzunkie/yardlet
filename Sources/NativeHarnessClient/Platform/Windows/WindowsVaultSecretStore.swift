import Crypto
import Foundation
import WinSDK

protocol WindowsVaultKeySource: Sendable {
    func answer(to challenge: Data, creating: Bool) throws -> Data
    func forget() throws
}

final class WindowsVaultSecretStore: VaultSecretStoring, @unchecked Sendable {
    enum Failure: Error, Equatable, LocalizedError {
        case notConfirmed
        case otherKey
        case damaged

        var errorDescription: String? {
            switch self {
            case .notConfirmed: L10n.string("Windows Hello didn't confirm, so your passwords stay locked.")
            case .otherKey: L10n.string("Windows Hello was set up again, so the saved passwords can't be opened. Delete all passwords to start over.")
            case .damaged: L10n.string("Yardlet could not read this saved password.")
            }
        }
    }

    private struct KeyFile: Codable {
        var version = 1
        var challenge: Data
        var sealedKey: Data
    }

    private static let keyName = "key.json"
    private static let walletName = "wallet"
    private static let showsCredentialsName = "shows-credentials"
    private static let besideSignIns = [walletName, showsCredentialsName]

    let directory: URL
    private let keys: any WindowsVaultKeySource
    private let onOpen: @Sendable () -> Void
    private let lock = NSLock()
    private var held: WindowsHeldKey?

    init(directory: URL, keys: any WindowsVaultKeySource, onOpen: @escaping @Sendable () -> Void = {}) {
        self.directory = directory
        self.keys = keys
        self.onOpen = onOpen
    }

    var isOpen: Bool { lock.withLock { held != nil } }

    func load(_ id: Foundation.UUID) throws -> VaultSecret? { try read(id.uuidString) }
    func save(_ secret: VaultSecret, for id: Foundation.UUID) throws { try write(secret, as: id.uuidString) }
    func delete(_ id: Foundation.UUID) throws { try remove(id.uuidString) }

    var holdsWallet: Bool {
        StateFile.exists(file(Self.walletName + Self.suffix))
    }

    func loadWallet() throws -> VaultWallet? {
        do { return try read(Self.walletName) } catch Failure.otherKey { return nil }
    }

    func saveWallet(_ wallet: VaultWallet?) throws {
        guard let wallet, !wallet.isEmpty else { return try remove(Self.walletName) }
        try write(wallet, as: Self.walletName)
    }

    func loadShowsCredentials() throws -> Bool {
        guard isOpen else { return false }
        return try read(Self.showsCredentialsName) ?? false
    }

    func saveShowsCredentials(_ shows: Bool) throws {
        guard shows else { return try remove(Self.showsCredentialsName) }
        try write(true, as: Self.showsCredentialsName)
    }

    func unlock() throws { _ = try open(creating: true) }

    func deleteAll() throws { try deleteAll(keeping: nil) }

    func deleteAll(keeping wallet: VaultWallet?) throws {
        try saveWallet(wallet)
        var kept = wallet?.isEmpty == false ? [Self.walletName] : []
        if (try? loadShowsCredentials()) == true { kept.append(Self.showsCredentialsName) }
        for name in try sealedNames() where !kept.contains(name) { try remove(name) }
        guard kept.isEmpty else { return }
        try removeFile(Self.keyName)
        lock.withLock { held = nil }
        try keys.forget()
    }

    private static let suffix = ".sealed"

    private func file(_ name: String) -> URL { directory.appending(path: name) }

    private func read<Value: Decodable>(_ name: String) throws -> Value? {
        guard let sealed = try contents(name + Self.suffix) else { return nil }
        guard let key = try open(creating: false) else { throw Failure.otherKey }
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
              let data = try? AES.GCM.open(box, using: key, authenticating: Data(name.utf8)),
              let value = try? JSONDecoder().decode(Value.self, from: data) else { throw Failure.damaged }
        return value
    }

    private func write(_ value: some Encodable, as name: String) throws {
        guard let key = try open(creating: true) else { throw Failure.notConfirmed }
        let data = try JSONEncoder().encode(value)
        guard let sealed = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8)).combined else {
            throw Failure.damaged
        }
        try put(sealed, as: name + Self.suffix)
    }

    private func remove(_ name: String) throws { try removeFile(name + Self.suffix) }

    private func contents(_ name: String) throws -> Data? { try StateFile.data(file(name)) }

    private func put(_ data: Data, as name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = file(name)
        try StateFile.patiently { try data.write(to: url, options: .atomic) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        try? handle.synchronize()
        try? handle.close()
    }

    private func removeFile(_ name: String) throws {
        let url = file(name)
        guard StateFile.exists(url) else { return }
        try StateFile.patiently { try FileManager.default.removeItem(at: url) }
    }

    private func sealedNames() throws -> [String] {
        guard StateFile.exists(directory) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: directory.nativePath)
            .filter { $0.hasSuffix(Self.suffix) }.map { String($0.dropLast(Self.suffix.count)) }
    }

    func holdsSignIns() throws -> Bool { try !sealedNames().allSatisfy(Self.besideSignIns.contains) }

    private func open(creating: Bool) throws -> SymmetricKey? {
        if let held = lock.withLock({ held }) { return try held.key() }
        let key: SymmetricKey
        if let saved = try savedKey(startingOver: creating && !holdsSignIns()) {
            key = saved
        } else {
            guard creating else { return nil }
            guard try !holdsSignIns() else { throw Failure.otherKey }
            let challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            key = SymmetricKey(size: .bits256)
            let answer = try keys.answer(to: challenge, creating: true)
            let sealed = try key.withUnsafeBytes {
                try AES.GCM.seal(Data($0), using: Self.wrappingKey(answer, challenge)).combined
            }
            guard let sealed else { throw Failure.damaged }
            for name in Self.besideSignIns { try remove(name) }
            try put(JSONEncoder().encode(KeyFile(challenge: challenge, sealedKey: sealed)), as: Self.keyName)
        }
        let made = try WindowsHeldKey(key)
        lock.withLock { held = made }
        onOpen()
        return key
    }

    private func savedKey(startingOver: Bool) throws -> SymmetricKey? {
        guard let data = try contents(Self.keyName) else { return nil }
        do {
            guard let saved = try? JSONDecoder().decode(KeyFile.self, from: data) else { throw Failure.otherKey }
            let answer = try keys.answer(to: saved.challenge, creating: false)
            guard let box = try? AES.GCM.SealedBox(combined: saved.sealedKey),
                  let bytes = try? AES.GCM.open(box, using: Self.wrappingKey(answer, saved.challenge)),
                  bytes.count == 32 else { throw Failure.otherKey }
            return SymmetricKey(data: bytes)
        } catch Failure.otherKey where startingOver {
            return nil
        }
    }

    private static func wrappingKey(_ answer: Data, _ challenge: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: answer), salt: challenge,
                               info: Data("Yardlet passwords 1".utf8), outputByteCount: 32)
    }
}

final class WindowsHeldKey: @unchecked Sendable {
    private var bytes: [UInt8]
    private static let onlyThisProcess = DWORD(0)

    init(_ key: SymmetricKey) throws {
        bytes = key.withUnsafeBytes { Array($0) }
        guard Self.protect(&bytes, CryptProtectMemory) else { throw WindowsVaultSecretStore.Failure.damaged }
    }

    func key() throws -> SymmetricKey {
        var copy = bytes
        defer { for index in copy.indices { copy[index] = 0 } }
        guard Self.protect(&copy, CryptUnprotectMemory) else { throw WindowsVaultSecretStore.Failure.damaged }
        return SymmetricKey(data: copy)
    }

    private static func protect(_ bytes: inout [UInt8], _ call: (LPVOID?, DWORD, DWORD) -> Bool) -> Bool {
        let count = DWORD(bytes.count)
        return bytes.withUnsafeMutableBytes { call($0.baseAddress, count, onlyThisProcess) }
    }
}
