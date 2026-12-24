import Foundation

struct OneTimeCodeSetup: Equatable, Sendable {
    var secret: OneTimeCodeSecret
    var issuer: String
    var account: String

    var itemName: String { issuer.isEmpty ? account : issuer }

    static func setups(in text: String) -> (setups: [OneTimeCodeSetup], unsupported: Int) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "%20")
        guard let components = URLComponents(string: text) else { return ([], 0) }
        switch components.scheme?.lowercased() {
        case "otpauth":
            guard components.host?.lowercased() == "totp" else { return ([], 1) }
            guard let secret = OneTimeCodeSecret(setupText: text) else { return ([], 0) }
            var label = components.path
            if label.hasPrefix("/") { label.removeFirst() }
            let (prefix, rest) = split(label)
            let issuer = components.queryItems?.first { $0.name.lowercased() == "issuer" }?.value ?? ""
            let (finalIssuer, finalAccount) = cleanLabel(prefix: prefix, rest: rest, issuer: issuer, fullLabel: label)
            return ([OneTimeCodeSetup(secret: secret, issuer: finalIssuer, account: finalAccount)], 0)
        case "otpauth-migration":
            guard let data = components.queryItems?.first(where: { $0.name == "data" })?.value,
                  let payload = Data(base64Encoded: base64(data)) else { return ([], 0) }
            return migration(payload)
        default:
            return ([], 0)
        }
    }

    static func setups(in messages: [String]) -> (setups: [OneTimeCodeSetup], unsupported: Int) {
        messages.reduce(into: ([OneTimeCodeSetup](), 0)) { found, message in
            let codes = setups(in: message)
            for setup in codes.setups where !found.0.contains(where: { $0.secret.key == setup.secret.key }) {
                found.0.append(setup)
            }
            found.1 += codes.unsupported
        }
    }

    private static func cleanLabel(prefix: String, rest: String, issuer: String, fullLabel: String)
        -> (issuer: String, account: String) {
        let account = prefix.isEmpty || issuer.isEmpty
            || prefix.caseInsensitiveCompare(issuer) == .orderedSame ? rest : fullLabel
        let finalIssuer = issuer.isEmpty ? prefix : issuer
        let trimmedAccount = account.trimmingCharacters(in: .whitespaces)
        let finalAccount = !trimmedAccount.isEmpty && !finalIssuer.isEmpty
            && trimmedAccount.caseInsensitiveCompare(finalIssuer) == .orderedSame ? "" : trimmedAccount
        return (finalIssuer, finalAccount)
    }

    private static func split(_ label: String) -> (issuer: String, account: String) {
        let trim = { (text: Substring) in text.trimmingCharacters(in: .whitespaces) }
        guard let colon = label.firstIndex(of: ":") else { return ("", trim(label[...])) }
        return (trim(label[..<colon]), trim(label[label.index(after: colon)...]))
    }

    private static func base64(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return text
    }

    private static func migration(_ payload: Data) -> (setups: [OneTimeCodeSetup], unsupported: Int) {
        var setups: [OneTimeCodeSetup] = []
        var unsupported = 0
        var reader = ProtobufReader(payload)
        while let field = reader.next() {
            guard field.number == 1, case .bytes(let parameters) = field.value else { continue }
            var secret = Data(), name = "", issuer = ""
            var algorithm: OneTimeCodeSecret.Algorithm? = .sha1
            var digits = 6
            var isTOTP = true
            var inner = ProtobufReader(parameters)
            while let part = inner.next() {
                switch (part.number, part.value) {
                case (1, .bytes(let bytes)): secret = bytes
                case (2, .bytes(let bytes)): name = String(decoding: bytes, as: UTF8.self)
                case (3, .bytes(let bytes)): issuer = String(decoding: bytes, as: UTF8.self)
                case (4, .varint(let value)): algorithm = [0: .sha1, 1: .sha1, 2: .sha256, 3: .sha512][value]
                case (5, .varint(let value)): digits = value == 2 ? 8 : 6
                case (6, .varint(let value)): isTOTP = value != 1
                default: break
                }
            }
            guard isTOTP, let algorithm, !secret.isEmpty else {
                unsupported += 1
                continue
            }
            let (prefix, rest) = split(name)
            let (finalIssuer, finalAccount) = cleanLabel(prefix: prefix, rest: rest, issuer: issuer, fullLabel: name)
            setups.append(OneTimeCodeSetup(secret: OneTimeCodeSecret(key: secret, digits: digits, algorithm: algorithm),
                                           issuer: finalIssuer, account: finalAccount))
        }
        return (setups, unsupported)
    }
}

private struct ProtobufReader {
    enum Value {
        case varint(UInt64)
        case bytes(Data)
    }

    private let bytes: [UInt8]
    private var index = 0

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    mutating func next() -> (number: Int, value: Value)? {
        while index < bytes.count {
            guard let key = varint() else { return nil }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = varint() else { return nil }
                return (number, .varint(value))
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - index) else { return nil }
                let start = index
                index += Int(length)
                return (number, .bytes(Data(bytes[start..<index])))
            case 1 where index + 8 <= bytes.count: index += 8
            case 5 where index + 4 <= bytes.count: index += 4
            default: return nil
            }
        }
        return nil
    }

    private mutating func varint() -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            index += 1
            value |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }
}

extension VaultCenter {
    func importOneTimeCodes(_ setups: [OneTimeCodeSetup]) async -> Int {
        await beginChange()
        defer { endChange() }
        var saved = 0
        for setup in setups where await !hasStoredCode(setup.secret) {
            var name = setup.itemName.isEmpty ? L10n.string("Two-factor code") : setup.itemName
            if !setup.account.isEmpty, name != setup.account,
               items.contains(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
                name += " (\(setup.account))"
            }
            let item = VaultItem(name: name, sites: [], username: setup.account, policy: .always)
            guard (try? await saveItem(item, secret: VaultSecret(oneTimeCode: setup.secret))) != nil else {
                if isClosed { break }
                continue
            }
            saved += 1
        }
        if saved > 0 { _ = await linkSavedCodes() }
        return saved
    }

    func holds(_ secret: OneTimeCodeSecret) async -> Bool {
        await beginChange()
        defer { endChange() }
        return await hasStoredCode(secret)
    }

    func hasStoredCode(_ secret: OneTimeCodeSecret) async -> Bool {
        if isClosed, items.contains(where: \.hasOneTimeCode) { try? await open() }
        for item in items where item.hasOneTimeCode && !isClosed {
            if await self.secret(of: item.id)?.oneTimeCode?.key == secret.key { return true }
        }
        return false
    }

    func oneTimeCodeTarget(for setup: OneTimeCodeSetup, origin: String) -> VaultItem? {
        let here = items(for: origin)
        let account = setup.account
        if !account.isEmpty {
            let same = here.filter { $0.username.compare(account, options: .caseInsensitive) == .orderedSame }
            if same.count == 1 { return same[0] }
        }
        guard here.count == 1 else { return nil }
        if !account.isEmpty, !here[0].username.isEmpty,
           here[0].username.compare(account, options: .caseInsensitive) != .orderedSame {
            return nil
        }
        return here[0]
    }

    @discardableResult
    func saveOneTimeCode(_ setup: OneTimeCodeSetup, site: String, into item: VaultItem?) async throws -> VaultItem {
        await beginChange()
        defer { endChange() }
        if let requested = item {
            guard let item = items.first(where: { $0.id == requested.id }), item.sites == requested.sites,
                  item.username == requested.username, var secret = try? await trustedSecret(of: item) else {
                throw VaultRefusal(message: HostWords.passwordUnreadable)
            }
            secret.oneTimeCode = setup.secret
            try await saveItem(item, secret: secret)
            return items.first { $0.id == item.id } ?? item
        }
        let new = VaultItem(name: setup.issuer.isEmpty ? VaultSite.host(of: site) : setup.issuer, sites: [site],
                            username: setup.account, policy: .always)
        try await saveItem(new, secret: VaultSecret(oneTimeCode: setup.secret))
        return items.first { $0.id == new.id } ?? new
    }
}

extension VaultRefusal: LocalizedError {
    var errorDescription: String? { message }
}
