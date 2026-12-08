import Crypto
import Foundation

public enum MobileOutboxCodec {
    public static func seal(_ messages: [MobileQueuedMessage], key: SymmetricKey, macID: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let plain = try encoder.encode(messages)
        guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: Data(macID.utf8)).combined else {
            throw CryptoKitError.incorrectParameterSize
        }
        return sealed
    }

    public static func newKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public static func open(_ data: Data, key: SymmetricKey, macID: String) throws -> [MobileQueuedMessage] {
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(macID.utf8))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode([MobileQueuedMessage].self, from: plain)
    }
}

@MainActor
public final class MobileOutboxFileStore: MobileOutboxStoring {
    private let folder: URL
    private let keyData: () -> Data?

    public init(folder: URL, key: @escaping () -> Data?) {
        self.folder = folder
        keyData = key
    }

    private func key() -> SymmetricKey? {
        guard let data = keyData(), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    public func load(macID: String) -> [MobileQueuedMessage] {
        let file = file(macID)
        guard let data = try? Data(contentsOf: file) else { return [] }
        guard let key = key() else { return [] }
        guard let messages = try? MobileOutboxCodec.open(data, key: key, macID: macID) else {
            try? FileManager.default.removeItem(at: file)
            return []
        }
        return messages
    }

    public func save(_ messages: [MobileQueuedMessage], macID: String) {
        let file = file(macID)
        guard !messages.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let key = key(), let sealed = try? MobileOutboxCodec.seal(messages, key: key, macID: macID) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var excluded = folder
            try? excluded.setResourceValues(values)
            #if os(iOS)
            try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try sealed.write(to: file, options: .atomic)
            #endif
        } catch {
            return
        }
    }

    public func clear(macID: String) {
        try? FileManager.default.removeItem(at: file(macID))
    }

    public func keepOnly(_ macIDs: Set<String>) {
        let keep = Set(macIDs.map { file($0).lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    public func fileURL(macID: String) -> URL {
        file(macID)
    }

    private func file(_ macID: String) -> URL {
        let digest = SHA256.hash(data: Data(macID.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: digest + ".sealed")
    }
}
