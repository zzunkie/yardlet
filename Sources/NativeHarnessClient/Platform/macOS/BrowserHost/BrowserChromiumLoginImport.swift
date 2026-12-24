import AppKit
import CommonCrypto
import CryptoKit
import CSQLite
import Foundation
import Security

extension BrowserLoginImport {
    static let knownBrowsers: [Browser] = [
        ("Chrome", "Google/Chrome", "Chrome Safe Storage", "com.google.Chrome"),
        ("Edge", "Microsoft Edge", "Microsoft Edge Safe Storage", "com.microsoft.edgemac"),
        ("Brave", "BraveSoftware/Brave-Browser", "Brave Safe Storage", "com.brave.Browser"),
        ("Arc", "Arc/User Data", "Arc Safe Storage", "company.thebrowser.Browser"),
        ("Comet", "Comet", "Comet Safe Storage", "ai.perplexity.comet"),
        ("Vivaldi", "Vivaldi", "Vivaldi Safe Storage", "com.vivaldi.Vivaldi"),
        ("Opera", "com.operasoftware.Opera", "Opera Safe Storage", "com.operasoftware.Opera"),
        ("Opera GX", "com.operasoftware.OperaGX", "Opera Safe Storage", "com.operasoftware.OperaGX"),
        ("Whale", "Naver/Whale", "Whale Safe Storage", "com.naver.Whale"),
        ("Yandex", "Yandex/YandexBrowser", "Yandex Safe Storage", "ru.yandex.desktop.yandex-browser"),
        ("Helium", "net.imput.helium", "Helium Storage Key", "net.imput.helium"),
        ("Chromium", "Chromium", "Chromium Safe Storage", "org.chromium.Chromium")
    ].map { Browser(name: $0.0, folder: $0.1, kind: .chromium(keychainService: $0.2), bundleID: $0.3) } + [
        ("Firefox", "Firefox", "org.mozilla.firefox"),
        ("Zen", "zen", "app.zen-browser.zen"),
        ("Floorp", "Floorp", "app.floorp.Floorp"),
        ("LibreWolf", "librewolf", "net.librewolf.librewolf"),
        ("Waterfox", "Waterfox", "net.waterfox.waterfox")
    ].map { Browser(name: $0.0, folder: $0.1, kind: .firefox, bundleID: $0.2) }

    static var applicationSupport: URL {
        URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory).appending(path: "Library/Application Support", directoryHint: .isDirectory)
    }

    static func find(in applicationSupport: URL = BrowserLoginImport.applicationSupport, defaultBrowser: String? = nil) -> Found {
        find(in: applicationSupport, browsers: knownBrowsers, defaultBrowser: defaultBrowser)
    }

    static func defaultBrowserID() -> String? {
        guard let link = URL(string: "https://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: link) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }

    static let filesAndFoldersSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
    static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    static func chromiumProfiles(_ browser: Browser, root: URL, list: Data) -> [Profile] {
        guard let state = try? JSONSerialization.jsonObject(with: list) as? [String: Any],
              let profile = state["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any] else { return [] }
        let order = (profile["profiles_order"] as? [String] ?? []).filter { cache[$0] != nil }
        var folders = order + cache.keys.filter { !order.contains($0) }.sorted()
        if let last = profile["last_used"] as? String, let index = folders.firstIndex(of: last) {
            folders.insert(folders.remove(at: index), at: 0)
        }
        if !folders.contains("") { folders.append("") }
        return folders.compactMap { folder in
            let profileRoot = folder.isEmpty ? root : root.appending(path: folder, directoryHint: .isDirectory)
            let candidates = ["Network/Cookies", "Cookies"].map { profileRoot.appending(path: $0) }
            guard let cookies = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
            else { return nil }
            let info = cache[folder] as? [String: Any]
            let name = (info?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? folder
            return Profile(browser: browser, folder: folder, name: name, cookies: cookies,
                           history: existing(profileRoot.appending(path: "History")))
        }
    }

    static func chromiumHostsQuery(_ handle: OpaquePointer, now: Date) -> String? {
        Table(handle).map {
            """
            SELECT host_key, MAX(\($0.lastAccess)) FROM cookies WHERE \($0.unpartitioned) AND NOT (\($0.expired(now)))
            GROUP BY host_key
            """
        }
    }

    static func chromiumVisitsQuery(_ handle: OpaquePointer, after: Int64) -> (sql: String, epoch: Int64)? {
        guard columns(handle, "urls").isSuperset(of: ["id", "url", "title", "hidden"]),
              columns(handle, "visits").isSuperset(of: ["url", "visit_time", "transition"]) else { return nil }
        return ("""
            SELECT u.url, u.title, v.visit_time, (v.transition & 255) = 1 FROM visits v
            JOIN urls u ON u.id = v.url
            WHERE u.hidden = 0 AND v.visit_time > \(after + chromiumEpochOffset)
              AND (v.transition & 536870912) != 0 AND (v.transition & 255) NOT IN (3, 4, 8, 10)
            ORDER BY v.visit_time DESC
            """, chromiumEpochOffset)
    }

    static func cookies(in profile: Profile, sites: [String], password: Data, now: Date = Date()) throws -> [BrowserImportedCookie] {
        if profile.browser.kind == .firefox { return try firefoxCookies(in: profile, sites: sites, now: now) }
        guard var key = cookieKey(password: password) else { throw Failure.undecryptable }
        defer { key.resetBytes(in: 0..<key.count) }
        var failed = 0
        let cookies = try reading(profile.cookies) { handle -> [BrowserImportedCookie]? in
            guard let table = Table(handle) else { return nil }
            var version = 0
            _ = query(handle, "SELECT value FROM meta WHERE key = 'version'") { version = Int(text($0, 0)) ?? 0 }
            var found: [BrowserImportedCookie] = []
            let sql = """
                SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, \(table.sameSite),
                  \(table.priority), \(table.hasExpires)
                FROM cookies WHERE \(table.unpartitioned) AND NOT (\(table.expired(now)))
                """
            failed = 0
            guard query(handle, sql, each: { statement in
                let host = text(statement, 0)
                guard sites.contains(where: { covers($0.lowercased(), host) }) else { return }
                let encrypted = blob(statement, 3)
                let plain = encrypted.isEmpty ? Optional(Data(text(statement, 2).utf8))
                    : decrypt(encrypted, key: key, hostKey: host, version: version)
                guard let plain, let value = String(data: plain, encoding: .utf8) else {
                    failed += 1
                    return
                }
                let hasExpires = sqlite3_column_int64(statement, 10) != 0
                found.append(BrowserImportedCookie(
                    name: text(statement, 1), value: value, domain: host, path: text(statement, 4),
                    secure: sqlite3_column_int64(statement, 6) != 0, httpOnly: sqlite3_column_int64(statement, 7) != 0,
                    sameSite: min(max(Int(sqlite3_column_int64(statement, 8)) + 1, 0), 3),
                    priority: min(max(Int(sqlite3_column_int64(statement, 9)) - 1, -1), 1),
                    expires: hasExpires ? sqlite3_column_int64(statement, 5) : nil))
            }) != nil else { return nil }
            return found
        }
        if cookies.isEmpty, failed > 0 { throw Failure.undecryptable }
        return cookies
    }

    static func keychainPassword(for browser: Browser) throws -> Data {
        guard let service = browser.keychainService else { throw Failure.keychainMissing(browser: browser.name) }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, !data.isEmpty else { throw Failure.keychainMissing(browser: browser.name) }
            return data
        case errSecItemNotFound:
            throw Failure.keychainMissing(browser: browser.name)
        default:
            throw Failure.keychainDenied(browser: browser.name)
        }
    }

    static func cookieKey(password: Data) -> Data? {
        var key = Data(count: kCCKeySizeAES128)
        let salt = Array("saltysalt".utf8)
        let status = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self),
                                     password.count, salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                     keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
            }
        }
        return status == Int32(kCCSuccess) ? key : nil
    }

    static func decrypt(_ encrypted: Data, key: Data, hostKey: String, version: Int) -> Data? {
        let prefix = Data("v10".utf8)
        guard encrypted.count > prefix.count, encrypted.prefix(prefix.count) == prefix else { return nil }
        let body = encrypted.dropFirst(prefix.count)
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var output = Data(count: body.count + kCCBlockSizeAES128)
        var written = 0
        let outputSize = output.count
        let status = output.withUnsafeMutableBytes { out in
            body.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES128), CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, key.count, iv, input.baseAddress, body.count, out.baseAddress, outputSize, &written)
                }
            }
        }
        guard status == Int32(kCCSuccess) else { return nil }
        output.count = written
        guard version >= 24 else { return output }
        let hash = Data(SHA256.hash(data: Data(hostKey.utf8)))
        guard output.count >= hash.count, output.prefix(hash.count) == hash else { return nil }
        return Data(output.dropFirst(hash.count))
    }

    private struct Table {
        let sameSite: String
        let priority: String
        let hasExpires: String
        let lastAccess: String
        let unpartitioned: String

        init?(_ handle: OpaquePointer) {
            var columns = Set<String>()
            guard query(handle, "PRAGMA table_info(cookies)", each: { columns.insert(text($0, 1)) }) != nil else { return nil }
            let needed: Set = ["host_key", "name", "value", "encrypted_value", "path", "expires_utc", "is_secure", "is_httponly"]
            guard needed.isSubset(of: columns) else { return nil }
            sameSite = columns.contains("samesite") ? "samesite" : "-1"
            priority = columns.contains("priority") ? "priority" : "1"
            hasExpires = columns.contains("has_expires") ? "has_expires"
                : columns.contains("is_persistent") ? "is_persistent" : "expires_utc != 0"
            lastAccess = columns.contains("last_access_utc") ? "last_access_utc" : "0"
            unpartitioned = columns.contains("top_frame_site_key") ? "top_frame_site_key = ''" : "1"
        }

        func expired(_ now: Date) -> String {
            let chromiumNow = Int64(now.timeIntervalSince1970 * 1_000_000) + chromiumEpochOffset
            return "\(hasExpires) != 0 AND expires_utc <= \(chromiumNow)"
        }
    }

    private static func blob(_ statement: OpaquePointer, _ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}

extension BrowserLoginImport.Browser {
    var keychainService: String? {
        guard case .chromium(let service) = kind else { return nil }
        return service
    }
}
