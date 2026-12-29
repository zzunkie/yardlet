import Crypto
import Foundation

enum VaultBackup {
    static let format = "yardlet-vault-backup"
    static let version = 1
    static let fileExtension = "yardletbackup"
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let keyLength = 30

    struct Contents: Codable, Equatable, Sendable {
        struct Item: Codable, Equatable, Sendable {
            var name: String
            var sites: [String]
            var username: String
            var policy: VaultItem.Policy
            var createdAt: Date
            var fields: [VaultFormField]?
            var password: String?
            var secretFields: [VaultFormField]?
            var oneTimeCode: OneTimeCodeSecret?
            var previousPasswords: [VaultPreviousPassword]?
            var hadPasskey: Bool
        }

        var items: [Item]
        var wallet: VaultWallet?
    }

    enum Failure: Error, Equatable, LocalizedError {
        case notABackup
        case newerVersion
        case wrongKey
        case noRandomKey

        var errorDescription: String? {
            switch self {
            case .notABackup: L10n.string("This file is not a Yardlet backup.")
            case .newerVersion: L10n.string("A newer Yardlet made this backup. Update Yardlet to import it.")
            case .wrongKey: L10n.string("This recovery key does not open the backup.")
            case .noRandomKey: L10n.string("Yardlet could not make a recovery key. Try again.")
            }
        }
    }

    private struct Envelope: Codable {
        var format: String
        var version: Int
        var salt: Data
        var sealed: Data
    }

    static func makeRecoveryKey(randomBytes: (Int) -> [UInt8]?) -> String? {
        guard let bytes = randomBytes(keyLength), bytes.count == keyLength else { return nil }
        let characters = bytes.map { alphabet[Int($0 & 31)] }
        return stride(from: 0, to: keyLength, by: 5).map { String(characters[$0..<$0 + 5]) }.joined(separator: "-")
    }

    static func normalized(_ typed: String) -> String? {
        var key = ""
        for character in typed.uppercased() where !character.isWhitespace && character != "-" {
            switch character {
            case "O": key.append("0")
            case "I", "L": key.append("1")
            case _ where alphabet.contains(character): key.append(character)
            default: return nil
            }
        }
        return key.count == keyLength ? key : nil
    }

    static func isBackup(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Envelope.self, from: data))?.format == format
    }

    static func seal(_ contents: Contents, recoveryKey: String, salt: Data) throws -> Data {
        guard let key = normalized(recoveryKey) else { throw Failure.wrongKey }
        let plaintext = try JSONEncoder().encode(contents)
        let box = try AES.GCM.seal(plaintext, using: symmetricKey(key, version: version, salt: salt),
                                   authenticating: header(version: version, salt: salt))
        guard let sealed = box.combined else { throw Failure.wrongKey }
        return try JSONEncoder().encode(Envelope(format: format, version: version, salt: salt, sealed: sealed))
    }

    static func open(_ data: Data, recoveryKey: String) throws -> Contents {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.format == format else {
            throw Failure.notABackup
        }
        guard envelope.version <= version else { throw Failure.newerVersion }
        guard let key = normalized(recoveryKey),
              let box = try? AES.GCM.SealedBox(combined: envelope.sealed),
              let plaintext = try? AES.GCM.open(box, using: symmetricKey(key, version: envelope.version, salt: envelope.salt),
                                                authenticating: header(version: envelope.version, salt: envelope.salt))
        else { throw Failure.wrongKey }
        return try JSONDecoder().decode(Contents.self, from: plaintext)
    }

    private static func symmetricKey(_ normalizedKey: String, version: Int, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(normalizedKey.utf8)), salt: salt,
                               info: Data("\(format) \(version) key".utf8), outputByteCount: 32)
    }

    private static func header(version: Int, salt: Data) -> Data {
        Data("\(format)/\(version)/".utf8) + salt
    }
}

extension VaultCenter {
    struct BackupExport: Equatable {
        var recoveryKey: String
        var count: Int
        var unreadable: Int
    }

    struct BackupRestore: Equatable {
        var count: Int
        var walletCount: Int
        var passkeys: [String]
    }

    func exportBackup(isConfirmed: Bool = false,
                      choosingFile chooseFile: @MainActor (_ offersWallet: Bool) async -> (file: URL, includesWallet: Bool)?)
        async throws -> BackupExport? {
        guard isAllowedBuild else { return nil }
        if !isConfirmed, await !confirmPerson(L10n.string("back up all saved passwords to an encrypted file")) { return nil }
        let wallet = await loadWallet()
        guard let choice = await chooseFile(!wallet.isEmpty) else { return nil }
        var contents = VaultBackup.Contents(items: [], wallet: nil)
        var unreadable = 0
        await beginChange()
        do {
            defer { endChange() }
            if choice.includesWallet {
                let current = try await readWallet()
                if !current.isEmpty { contents.wallet = current }
            }
            for item in items {
                guard let secret = await secret(of: item.id) else {
                    if item.hasPassword || item.hasOneTimeCode || item.hasPasskey { unreadable += 1 }
                    continue
                }
                contents.items.append(VaultBackup.Contents.Item(
                    name: item.name, sites: secret.savedSites ?? item.sites, username: item.username,
                    policy: secret.savedPolicy ?? item.policy, createdAt: item.createdAt, fields: item.fields,
                    password: secret.password, secretFields: secret.fields, oneTimeCode: secret.oneTimeCode,
                    previousPasswords: secret.previousPasswords, hadPasskey: secret.passkey != nil))
            }
        }
        guard let key = VaultBackup.makeRecoveryKey(randomBytes: randomBytes),
              let salt = randomBytes(32) else { throw VaultBackup.Failure.noRandomKey }
        let data = try VaultBackup.seal(contents, recoveryKey: key, salt: Data(salt))
        try writeFile(data, to: choice.file)
        let count = contents.items.filter { !($0.password ?? "").isEmpty || $0.oneTimeCode != nil || $0.secretFields != nil }.count
        return BackupExport(recoveryKey: key, count: count, unreadable: unreadable)
    }

    @discardableResult
    func restoreBackup(_ contents: VaultBackup.Contents) async -> BackupRestore {
        await beginChange()
        defer { endChange() }
        var restore = BackupRestore(count: 0, walletCount: 0, passkeys: [])
        let suffixes = self.suffixes
        for entry in contents.items {
            if entry.hadPasskey {
                restore.passkeys.append(([entry.name] + entry.sites.prefix(1)).joined(separator: " · "))
            }
            var entry = entry
            var sites: [String] = []
            for site in entry.sites.compactMap({ VaultSite.normalize($0, suffixes: suffixes) }) where !sites.contains(site) {
                sites.append(site)
            }
            entry.sites = sites
            if sites.isEmpty {
                entry.password = nil
                entry.secretFields = nil
            }
            let password = entry.password ?? ""
            guard !password.isEmpty || entry.oneTimeCode != nil || !(entry.secretFields ?? []).isEmpty else { continue }
            if entry.sites.isEmpty, let code = entry.oneTimeCode, await hasStoredCode(code) { continue }
            if let existing = items.first(where: { item in
                item.username == entry.username && item.sites.contains { entry.sites.contains($0) }
            }) {
                guard var secret = try? await trustedSecret(of: existing) else { continue }
                var changed = false
                if (secret.password ?? "").isEmpty, !password.isEmpty {
                    secret.password = password
                    changed = true
                } else if let current = secret.password, !password.isEmpty, password != current,
                          !(secret.previousPasswords ?? []).contains(where: { $0.password == password }),
                          (secret.previousPasswords ?? []).count < Self.previousPasswordsKept {
                    secret.previousPasswords = (secret.previousPasswords ?? [])
                        + [VaultPreviousPassword(password: password, replacedAt: Date())]
                    changed = true
                }
                if secret.oneTimeCode == nil, let code = entry.oneTimeCode {
                    secret.oneTimeCode = code
                    changed = true
                }
                guard changed, (try? await saveItem(existing, secret: secret)) != nil else { continue }
            } else {
                var name = entry.name
                if !entry.username.isEmpty,
                   items.contains(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
                    name += " (\(entry.username))"
                }
                let item = VaultItem(name: name, sites: entry.sites, username: entry.username, policy: entry.policy,
                                     createdAt: entry.createdAt, fields: entry.fields)
                let secret = VaultSecret(password: password.isEmpty ? nil : password, fields: entry.secretFields,
                                         oneTimeCode: entry.oneTimeCode, previousPasswords: entry.previousPasswords)
                guard (try? await saveItem(item, secret: secret)) != nil else { continue }
            }
            restore.count += 1
        }
        if let incoming = contents.wallet, var merged = try? await readWallet() {
            let previousCount = merged.addresses.count + merged.cards.count
            for var address in incoming.addresses {
                address.id = UUID()
                guard !merged.addresses.contains(where: { var saved = $0; saved.id = address.id; return saved == address })
                else { continue }
                merged.addresses.append(address)
            }
            for var card in incoming.cards {
                card.id = UUID()
                guard !merged.cards.contains(where: { var saved = $0; saved.id = card.id; return saved == card })
                else { continue }
                merged.cards.append(card)
            }
            let added = merged.addresses.count + merged.cards.count - previousCount
            if added > 0, (try? await storeWallet(merged)) != nil { restore.walletCount = added }
        }
        if restore.count > 0 { _ = await linkSavedCodes() }
        return restore
    }
}
