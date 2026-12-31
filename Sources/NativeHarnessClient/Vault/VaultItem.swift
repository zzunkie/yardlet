import Foundation

struct VaultItem: Codable, Identifiable, Equatable, Sendable {
    enum Policy: String, Codable, CaseIterable, Sendable {
        case always
        case whileUnlocked
        case everyTime
    }

    var id: UUID
    var name: String
    var sites: [String]
    var username: String
    var hasPassword: Bool
    var hasOneTimeCode: Bool
    var hasPasskey: Bool
    var policy: Policy
    var createdAt: Date
    var lastUsedAt: Date?
    var fields: [VaultFormField]?
    var passkeyMadeAt: Date?

    init(id: UUID = UUID(), name: String, sites: [String], username: String, hasPassword: Bool = false,
         hasOneTimeCode: Bool = false, hasPasskey: Bool = false, policy: Policy = .always,
         createdAt: Date = Date(), lastUsedAt: Date? = nil, fields: [VaultFormField]? = nil) {
        self.id = id
        self.name = name
        self.sites = sites
        self.username = username
        self.hasPassword = hasPassword
        self.hasOneTimeCode = hasOneTimeCode
        self.hasPasskey = hasPasskey
        self.policy = policy
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.fields = fields
    }

    var identity: String {
        ([username] + (fields ?? []).map(\.value)).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var accountTitle: String { username.isEmpty ? name : username }

    var passkeyLine: String {
        guard let made = passkeyMadeAt ?? (hasPassword || hasOneTimeCode ? nil : createdAt) else { return L10n.string("Passkey") }
        return L10n.format("Passkey · made %@", made.formatted(date: .abbreviated, time: .omitted))
    }

    func matches(_ query: String) -> Bool {
        let fields = [name, username] + (self.fields ?? []).map(\.value) + sites
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedStandardContains(word) }
        }
    }

    func admits(_ submitted: [VaultFormField]) -> Bool {
        !(fields ?? []).contains { saved in submitted.contains { $0.isSameField(as: saved) && $0.value != saved.value } }
    }

    func merging(_ submitted: [VaultFormField]) -> [VaultFormField]? {
        (fields ?? []).merging(submitted)
    }
}

struct VaultFormField: Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var label: String
    var value: String

    func isSameField(as other: VaultFormField) -> Bool {
        func same(_ a: String, _ b: String) -> Bool { !a.isEmpty && a.caseInsensitiveCompare(b) == .orderedSame }
        return same(id, other.id) || same(name, other.name) || same(label, other.label)
    }

    var title: String { [label, name, id].first { !$0.isEmpty } ?? "" }
}

extension Array where Element == VaultFormField {
    func merging(_ submitted: [VaultFormField]) -> [VaultFormField]? {
        var merged = self
        for field in submitted where !field.value.isEmpty {
            if let index = merged.firstIndex(where: { $0.isSameField(as: field) }) {
                merged[index] = field
                merged.removeAll { $0 != field && $0.isSameField(as: field) }
            } else {
                merged.append(field)
            }
        }
        return merged.isEmpty ? nil : merged
    }
}

struct VaultSecret: Codable, Equatable, Sendable {
    var password: String?
    var fields: [VaultFormField]?
    var oneTimeCode: OneTimeCodeSecret?
    var passkey: VaultPasskey?
    var savedSites: [String]?
    var savedPolicy: VaultItem.Policy?
    var previousPasswords: [VaultPreviousPassword]?

    init(password: String? = nil, fields: [VaultFormField]? = nil, oneTimeCode: OneTimeCodeSecret? = nil,
         passkey: VaultPasskey? = nil, previousPasswords: [VaultPreviousPassword]? = nil) {
        self.password = password
        self.fields = fields
        self.oneTimeCode = oneTimeCode
        self.passkey = passkey
        self.previousPasswords = previousPasswords
    }
}

struct VaultPreviousPassword: Codable, Equatable, Sendable {
    var password: String
    var replacedAt: Date
}

struct VaultPasskey: Codable, Equatable, Sendable {
    var credentialID: String
    var relyingPartyID: String
    var userHandle: String
    var privateKey: String
    var signCount: Int
}

struct OneTimeCodeSecret: Codable, Equatable, Sendable {
    enum Algorithm: String, Codable, Sendable {
        case sha1, sha256, sha512
    }

    var key: Data
    var digits: Int
    var period: Int
    var algorithm: Algorithm

    init(key: Data, digits: Int = 6, period: Int = 30, algorithm: Algorithm = .sha1) {
        self.key = key
        self.digits = digits
        self.period = period
        self.algorithm = algorithm
    }

    init?(setupText: String) {
        let text = setupText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: text), components.scheme?.lowercased() == "otpauth" {
            guard components.host?.lowercased() == "totp" else { return nil }
            let query = Dictionary((components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }) { $1 }
            guard let secret = query["secret"], let key = Base32.decode(secret) else { return nil }
            let digits = query["digits"].flatMap(Int.init) ?? 6
            let period = query["period"].flatMap(Int.init) ?? 30
            let algorithm = query["algorithm"].flatMap { Algorithm(rawValue: $0.lowercased()) } ?? .sha1
            guard (6...8).contains(digits), period > 0 else { return nil }
            self.init(key: key, digits: digits, period: period, algorithm: algorithm)
        } else {
            guard let key = Base32.decode(text), !key.isEmpty else { return nil }
            self.init(key: key)
        }
    }
}

enum OneTimeCode {
    typealias HMAC = (OneTimeCodeSecret.Algorithm, _ key: Data, _ message: Data) -> Data

    static func code(for secret: OneTimeCodeSecret, at date: Date, hmac: HMAC) -> String {
        let counter = UInt64(max(0, date.timeIntervalSince1970) / Double(secret.period))
        let message = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        let hash = [UInt8](hmac(secret.algorithm, secret.key, message))
        guard let last = hash.last else { return "" }
        let offset = Int(last & 0x0f)
        guard offset + 3 < hash.count else { return "" }
        let binary = (UInt32(hash[offset] & 0x7f) << 24) | (UInt32(hash[offset + 1]) << 16)
            | (UInt32(hash[offset + 2]) << 8) | UInt32(hash[offset + 3])
        var modulus: UInt32 = 1
        for _ in 0..<secret.digits { modulus *= 10 }
        let value = String(binary % modulus)
        return String(repeating: "0", count: max(0, secret.digits - value.count)) + value
    }
}

enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func encode(_ data: Data) -> String {
        var bits: UInt32 = 0
        var count = 0
        var text = ""
        for byte in data {
            bits = (bits << 8) | UInt32(byte)
            count += 8
            while count >= 5 {
                count -= 5
                text.append(alphabet[Int((bits >> UInt32(count)) & 31)])
            }
        }
        if count > 0 { text.append(alphabet[Int((bits << UInt32(5 - count)) & 31)]) }
        return text
    }

    static func decode(_ text: String) -> Data? {
        var bits: UInt32 = 0
        var count = 0
        var bytes: [UInt8] = []
        for character in text.uppercased() where character != " " && character != "-" && character != "=" {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            bits = (bits << 5) | UInt32(index)
            count += 5
            if count >= 8 {
                count -= 8
                bytes.append(UInt8((bits >> UInt32(count)) & 0xff))
            }
        }
        return Data(bytes)
    }
}
