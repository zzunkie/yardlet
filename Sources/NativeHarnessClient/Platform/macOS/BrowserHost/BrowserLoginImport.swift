import AppKit
import CommonCrypto
import CryptoKit
import CSQLite
import Foundation
import Security

enum BrowserLoginImport {
    struct Browser: Hashable, Sendable {
        enum Kind: Hashable, Sendable {
            case chromium(keychainService: String)
            case firefox
        }

        var name: String
        var folder: String
        var kind: Kind
        var bundleID: String

        var keychainService: String? {
            guard case .chromium(let service) = kind else { return nil }
            return service
        }
    }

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

    struct Profile: Hashable, Identifiable, Sendable {
        var browser: Browser
        var folder: String
        var name: String
        var cookies: URL
        var history: URL?
        var id: String { browser.name + "/" + folder }
        var title: String { folder.isEmpty ? browser.name : "\(browser.name) · \(name)" }
    }

    enum Choice: Hashable, Identifiable, Sendable {
        case profile(Profile)
        case unreadable(Browser)

        var browser: Browser {
            switch self {
            case .profile(let profile): profile.browser
            case .unreadable(let browser): browser
            }
        }

        var id: String {
            switch self {
            case .profile(let profile): profile.id
            case .unreadable(let browser): browser.name
            }
        }

        var title: String {
            switch self {
            case .profile(let profile): profile.title
            case .unreadable(let browser): browser.name
            }
        }
    }

    struct Found: Sendable {
        var choices: [Choice]

        var profiles: [Profile] {
            choices.compactMap { if case .profile(let profile) = $0 { profile } else { nil } }
        }

        var unreadable: [Browser] {
            choices.compactMap { if case .unreadable(let browser) = $0 { browser } else { nil } }
        }
    }

    struct Site: Hashable, Identifiable, Sendable {
        var domain: String
        var lastUsed: Int64
        var id: String { domain }
    }

    enum Failure: LocalizedError, Equatable {
        case unreadable
        case historyUnreadable
        case keychainMissing(browser: String)
        case keychainDenied(browser: String)
        case undecryptable
        case hostDidNotAnswer

        var errorDescription: String? {
            switch self {
            case .unreadable:
                L10n.string("The browser's cookies could not be read. Try again in a moment.")
            case .historyUnreadable:
                L10n.string("The browser's visit history could not be read. Try again in a moment.")
            case .keychainMissing(let browser):
                L10n.format("%@'s cookie key is not in the keychain.", browser)
            case .keychainDenied(let browser):
                L10n.format("Nothing was imported: access to %@'s keychain item was not allowed.", browser)
            case .undecryptable:
                L10n.string("The browser's cookies could not be decrypted with its key.")
            case .hostDidNotAnswer:
                L10n.string("Yardlet's browser did not take the sign-ins. Try again.")
            }
        }
    }

    static var applicationSupport: URL {
        URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory).appending(path: "Library/Application Support", directoryHint: .isDirectory)
    }

    static func defaultBrowserID() -> String? {
        guard let link = URL(string: "https://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: link) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }

    static let filesAndFoldersSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
    static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    static func find(in applicationSupport: URL = BrowserLoginImport.applicationSupport,
                     browsers: [Browser] = knownBrowsers, defaultBrowser: String? = nil) -> Found {
        var ordered = browsers
        if let defaultBrowser,
           let index = ordered.firstIndex(where: { $0.bundleID.caseInsensitiveCompare(defaultBrowser) == .orderedSame }) {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        var found = Found(choices: [])
        for browser in ordered {
            let root = applicationSupport.appending(path: browser.folder, directoryHint: .isDirectory)
            let list = root.appending(path: browser.kind == .firefox ? "profiles.ini" : "Local State")
            let data: Data
            do {
                data = try Data(contentsOf: list)
            } catch {
                if isRefused(error) || FileManager.default.fileExists(atPath: list.path(percentEncoded: false)) {
                    found.choices.append(.unreadable(browser))
                }
                continue
            }
            let profiles = browser.kind == .firefox ? firefoxProfiles(browser, root: root, list: data)
                : chromiumProfiles(browser, root: root, list: data)
            found.choices += profiles.map(Choice.profile)
        }
        return found
    }

    private static func isRefused(_ error: Error) -> Bool {
        if (error as? CocoaError)?.code == .fileReadNoPermission { return true }
        guard let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(underlying.code)
    }

    private static func chromiumProfiles(_ browser: Browser, root: URL, list: Data) -> [Profile] {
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

    private static func firefoxProfiles(_ browser: Browser, root: URL, list: Data) -> [Profile] {
        var sections: [(name: String, values: [String: String])] = []
        for line in String(decoding: list, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), line.hasSuffix("]") {
                sections.append((String(line.dropFirst().dropLast()), [:]))
            } else if let equals = line.firstIndex(of: "="), !sections.isEmpty {
                sections[sections.count - 1].values[String(line[..<equals])] = String(line[line.index(after: equals)...])
            }
        }
        let profiles = sections.filter { $0.name.hasPrefix("Profile") && $0.values["Path"] != nil }.map { $0.values }
        let paths = profiles.compactMap { $0["Path"] }
        let first = sections.filter { $0.name.hasPrefix("Install") }.compactMap { $0.values["Default"] }
            + profiles.filter { $0["Default"] == "1" }.compactMap { $0["Path"] }
        var order: [String] = []
        for path in first.filter({ paths.contains($0) }) + paths where !order.contains(path) { order.append(path) }
        return order.compactMap { path in
            guard let values = profiles.first(where: { $0["Path"] == path }) else { return nil }
            let folder = values["IsRelative"] == "1" ? root.appending(path: path, directoryHint: .isDirectory)
                : URL(filePath: path, directoryHint: .isDirectory)
            let cookies = folder.appending(path: "cookies.sqlite")
            guard FileManager.default.fileExists(atPath: cookies.path(percentEncoded: false)) else { return nil }
            let name = values["Name"].flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
            return Profile(browser: browser, folder: path, name: name, cookies: cookies,
                           history: existing(folder.appending(path: "places.sqlite")))
        }
    }

    private static func existing(_ file: URL) -> URL? {
        FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? file : nil
    }

    static func sites(in profile: Profile, suffixes: PublicSuffixList = .bundled, now: Date = Date()) throws -> [Site] {
        let hosts = try reading(profile.cookies) { handle -> [String: Int64]? in
            let sql: String
            if profile.browser.kind == .firefox {
                guard let table = MozTable(handle) else { return nil }
                sql = """
                    SELECT host, MAX(lastAccessed) + \(chromiumEpochOffset) FROM moz_cookies
                    WHERE \(table.unpartitioned) AND \(table.unexpired(now)) GROUP BY host
                    """
            } else {
                guard let table = Table(handle) else { return nil }
                sql = """
                    SELECT host_key, MAX(\(table.lastAccess)) FROM cookies WHERE \(table.unpartitioned) AND NOT (\(table.expired(now)))
                    GROUP BY host_key
                    """
            }
            var hosts: [String: Int64] = [:]
            guard query(handle, sql, each: { hosts[text($0, 0)] = sqlite3_column_int64($0, 1) }) != nil else { return nil }
            return hosts
        }
        var sites: [String: Int64] = [:]
        for (host, used) in hosts where !host.isEmpty {
            sites[site(of: host, suffixes: suffixes)] = max(sites[site(of: host, suffixes: suffixes)] ?? 0, used)
        }
        return sites.map { Site(domain: $0.key, lastUsed: $0.value) }
            .sorted { $0.lastUsed != $1.lastUsed ? $0.lastUsed > $1.lastUsed : $0.domain < $1.domain }
    }

    static func site(of hostKey: String, suffixes: PublicSuffixList = .bundled) -> String {
        let host = (hostKey.hasPrefix(".") ? String(hostKey.dropFirst()) : hostKey).lowercased()
        let isAddress = host.contains(":") || host.split(separator: ".").allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        guard !isAddress else { return host }
        return suffixes.registrableDomain(of: host) ?? host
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

    private static func firefoxCookies(in profile: Profile, sites: [String], now: Date) throws -> [BrowserImportedCookie] {
        try reading(profile.cookies) { handle -> [BrowserImportedCookie]? in
            guard let table = MozTable(handle) else { return nil }
            var found: [BrowserImportedCookie] = []
            let sql = """
                SELECT host, name, value, path, expiry, isSecure, isHttpOnly, \(table.sameSite), \(table.rawSameSite)
                FROM moz_cookies WHERE \(table.unpartitioned) AND \(table.unexpired(now))
                """
            guard query(handle, sql, each: { statement in
                let host = text(statement, 0)
                guard sites.contains(where: { covers($0.lowercased(), host) }) else { return }
                let secure = sqlite3_column_int64(statement, 5) != 0
                found.append(BrowserImportedCookie(
                    name: text(statement, 1), value: text(statement, 2), domain: host, path: text(statement, 3),
                    secure: secure, httpOnly: sqlite3_column_int64(statement, 6) != 0,
                    sameSite: MozTable.sameSite(Int(sqlite3_column_int64(statement, 7)), raw: Int(sqlite3_column_int64(statement, 8)),
                                                secure: secure),
                    priority: 0, expires: table.chromiumExpiry(sqlite3_column_int64(statement, 4))))
            }) != nil else { return nil }
            return found
        }
    }

    static func covers(_ site: String, _ hostKey: String) -> Bool {
        let host = (hostKey.hasPrefix(".") ? String(hostKey.dropFirst()) : hostKey).lowercased()
        return host == site || host.hasSuffix("." + site)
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

    static func history(in profile: Profile, since: Date?, now: Date = Date()) throws -> BrowserAddressHistory.Imported {
        guard let database = profile.history else { return BrowserAddressHistory.Imported() }
        let start = BrowserAddressHistory.Importer(now: now, since: since)
        let after = Int64((start.after.timeIntervalSince1970 * 1_000_000).rounded(.up))
        do {
            return try reading(database) { handle -> BrowserAddressHistory.Imported? in
                var importer = start
                let sql: String
                let epoch: Int64
                if profile.browser.kind == .firefox {
                    guard columns(handle, "moz_places").isSuperset(of: ["id", "url", "title", "hidden"]),
                          columns(handle, "moz_historyvisits").isSuperset(of: ["place_id", "visit_date", "visit_type"])
                    else { return nil }
                    sql = """
                        SELECT p.url, p.title, v.visit_date, v.visit_type = 2 FROM moz_historyvisits v
                        JOIN moz_places p ON p.id = v.place_id
                        WHERE p.hidden = 0 AND v.visit_date > \(after) AND v.visit_type NOT IN (0, 4, 7, 8, 9)
                        ORDER BY v.visit_date DESC
                        """
                    epoch = 0
                } else {
                    guard columns(handle, "urls").isSuperset(of: ["id", "url", "title", "hidden"]),
                          columns(handle, "visits").isSuperset(of: ["url", "visit_time", "transition"]) else { return nil }
                    sql = """
                        SELECT u.url, u.title, v.visit_time, (v.transition & 255) = 1 FROM visits v
                        JOIN urls u ON u.id = v.url
                        WHERE u.hidden = 0 AND v.visit_time > \(after + chromiumEpochOffset)
                          AND (v.transition & 536870912) != 0 AND (v.transition & 255) NOT IN (3, 4, 8, 10)
                        ORDER BY v.visit_time DESC
                        """
                    epoch = chromiumEpochOffset
                }
                guard query(handle, sql, each: { statement in
                    let micros = sqlite3_column_int64(statement, 2) - epoch
                    importer.add(text(statement, 0), title: text(statement, 1),
                                 date: Date(timeIntervalSince1970: Double(micros) / 1_000_000),
                                 typed: sqlite3_column_int64(statement, 3) != 0)
                }) != nil else { return nil }
                return importer.result
            }
        } catch Failure.unreadable {
            throw Failure.historyUnreadable
        }
    }

    private static func columns(_ handle: OpaquePointer, _ table: String) -> Set<String> {
        var columns = Set<String>()
        _ = query(handle, "PRAGMA table_info(\(table))") { columns.insert(text($0, 1)) }
        return columns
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

    private static let chromiumEpochOffset: Int64 = 11_644_473_600 * 1_000_000

    private struct MozTable {
        let expiryPerSecond: Int64
        let sameSite: String
        let rawSameSite: String
        let unpartitioned: String

        init?(_ handle: OpaquePointer) {
            var columns = Set<String>()
            guard query(handle, "PRAGMA table_info(moz_cookies)", each: { columns.insert(text($0, 1)) }) != nil else { return nil }
            let needed: Set = ["host", "name", "value", "path", "expiry", "lastAccessed", "isSecure", "isHttpOnly"]
            guard needed.isSubset(of: columns) else { return nil }
            var version: Int64 = 0
            _ = query(handle, "PRAGMA user_version") { version = sqlite3_column_int64($0, 0) }
            expiryPerSecond = version >= 16 ? 1000 : 1
            sameSite = columns.contains("sameSite") ? "sameSite" : "256"
            rawSameSite = columns.contains("rawSameSite") ? "rawSameSite" : "-1"
            unpartitioned = columns.contains("originAttributes") ? "originAttributes = ''" : "1"
        }

        func unexpired(_ now: Date) -> String {
            "expiry > \(Int64(now.timeIntervalSince1970 * Double(expiryPerSecond)))"
        }

        func chromiumExpiry(_ expiry: Int64) -> Int64 {
            min(expiry, 253_402_300_799 * expiryPerSecond) * (1_000_000 / expiryPerSecond) + chromiumEpochOffset
        }

        static func sameSite(_ value: Int, raw: Int, secure: Bool) -> Int {
            switch value {
            case 0: secure ? 1 : 0
            case 1: raw == 0 ? 0 : 2
            case 2: 3
            default: 0
            }
        }
    }

    private static func reading<T>(_ database: URL, _ body: (OpaquePointer) throws -> T?) throws -> T {
        let manager = FileManager.default
        for attempt in 0..<3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
            let folder = manager.temporaryDirectory.appending(path: "Yardlet browser import \(UUID().uuidString)", directoryHint: .isDirectory)
            guard (try? manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])) != nil else { continue }
            defer { try? manager.removeItem(at: folder) }
            let copy = folder.appending(path: database.lastPathComponent)
            do {
                for suffix in ["", "-journal", "-wal"] {
                    let file = URL(filePath: database.path(percentEncoded: false) + suffix)
                    guard suffix.isEmpty || manager.fileExists(atPath: file.path(percentEncoded: false)) else { continue }
                    try manager.copyItem(at: file, to: URL(filePath: copy.path(percentEncoded: false) + suffix))
                }
            } catch {
                continue
            }
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            guard sqlite3_open_v2(copy.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  let opened = handle else { continue }
            if let result = try body(opened) { return result }
        }
        throw Failure.unreadable
    }

    @discardableResult
    private static func query(_ handle: OpaquePointer, _ sql: String, each: (OpaquePointer) -> Void) -> Int? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else { return nil }
        defer { sqlite3_finalize(prepared) }
        var rows = 0
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW:
                each(prepared)
                rows += 1
            case SQLITE_DONE:
                return rows
            default:
                return nil
            }
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    private static func blob(_ statement: OpaquePointer, _ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}
