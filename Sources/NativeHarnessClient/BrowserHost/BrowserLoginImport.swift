import CSQLite
import Foundation

enum BrowserLoginImport {
    struct Browser: Hashable, Sendable {
        enum Kind: Hashable, Sendable {
            case firefox
#if os(macOS)
            case chromium(keychainService: String)
#endif
        }

        var name: String
        var folder: String
        var kind: Kind
        var bundleID: String
    }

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

    static func find(in applicationSupport: URL, browsers: [Browser], defaultBrowser: String? = nil) -> Found {
        var ordered = browsers
        if let defaultBrowser,
           let index = ordered.firstIndex(where: { $0.bundleID.caseInsensitiveCompare(defaultBrowser) == .orderedSame }) {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        var found = Found(choices: [])
        for browser in ordered {
            let root = applicationSupport.appending(path: browser.folder, directoryHint: .isDirectory)
            let list = root.appending(path: profileList(of: browser.kind))
            let data: Data
            do {
                data = try Data(contentsOf: list)
            } catch {
                if isRefused(error) || FileManager.default.fileExists(atPath: list.nativePath) {
                    found.choices.append(.unreadable(browser))
                }
                continue
            }
            found.choices += profiles(browser, root: root, list: data).map(Choice.profile)
        }
        return found
    }

    private static func profileList(of kind: Browser.Kind) -> String {
        switch kind {
        case .firefox: return "profiles.ini"
#if os(macOS)
        case .chromium: return "Local State"
#endif
        }
    }

    private static func profiles(_ browser: Browser, root: URL, list: Data) -> [Profile] {
        switch browser.kind {
        case .firefox: return firefoxProfiles(browser, root: root, list: list)
#if os(macOS)
        case .chromium: return chromiumProfiles(browser, root: root, list: list)
#endif
        }
    }

    private static func isRefused(_ error: Error) -> Bool {
        if (error as? CocoaError)?.code == .fileReadNoPermission { return true }
        guard let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(underlying.code)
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
            guard FileManager.default.fileExists(atPath: cookies.nativePath) else { return nil }
            let name = values["Name"].flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
            return Profile(browser: browser, folder: path, name: name, cookies: cookies,
                           history: existing(folder.appending(path: "places.sqlite")))
        }
    }

    static func existing(_ file: URL) -> URL? {
        FileManager.default.fileExists(atPath: file.nativePath) ? file : nil
    }

    static func sites(in profile: Profile, suffixes: PublicSuffixList = .bundled, now: Date = Date()) throws -> [Site] {
        let hosts = try reading(profile.cookies) { handle -> [String: Int64]? in
            guard let sql = hostsQuery(handle, of: profile.browser.kind, now: now) else { return nil }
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

    private static func hostsQuery(_ handle: OpaquePointer, of kind: Browser.Kind, now: Date) -> String? {
        switch kind {
        case .firefox:
            return MozTable(handle).map {
                """
                SELECT host, MAX(lastAccessed) + \(chromiumEpochOffset) FROM moz_cookies
                WHERE \($0.unpartitioned) AND \($0.unexpired(now)) GROUP BY host
                """
            }
#if os(macOS)
        case .chromium: return chromiumHostsQuery(handle, now: now)
#endif
        }
    }

    static func site(of hostKey: String, suffixes: PublicSuffixList = .bundled) -> String {
        let host = (hostKey.hasPrefix(".") ? String(hostKey.dropFirst()) : hostKey).lowercased()
        let isAddress = host.contains(":") || host.split(separator: ".").allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        guard !isAddress else { return host }
        return suffixes.registrableDomain(of: host) ?? host
    }

    static func covers(_ site: String, _ hostKey: String) -> Bool {
        let host = (hostKey.hasPrefix(".") ? String(hostKey.dropFirst()) : hostKey).lowercased()
        return host == site || host.hasSuffix("." + site)
    }

    static func firefoxCookies(in profile: Profile, sites: [String], now: Date = Date()) throws -> [BrowserImportedCookie] {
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

    static func history(in profile: Profile, since: Date?, now: Date = Date()) throws -> BrowserAddressHistory.Imported {
        guard let database = profile.history else { return BrowserAddressHistory.Imported() }
        let start = BrowserAddressHistory.Importer(now: now, since: since)
        let after = Int64((start.after.timeIntervalSince1970 * 1_000_000).rounded(.up))
        do {
            return try reading(database) { handle -> BrowserAddressHistory.Imported? in
                var importer = start
                guard let visits = visitsQuery(handle, of: profile.browser.kind, after: after),
                      query(handle, visits.sql, each: { statement in
                          let micros = sqlite3_column_int64(statement, 2) - visits.epoch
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

    private static func visitsQuery(_ handle: OpaquePointer, of kind: Browser.Kind, after: Int64) -> (sql: String, epoch: Int64)? {
        switch kind {
        case .firefox:
            guard columns(handle, "moz_places").isSuperset(of: ["id", "url", "title", "hidden"]),
                  columns(handle, "moz_historyvisits").isSuperset(of: ["place_id", "visit_date", "visit_type"])
            else { return nil }
            return ("""
                SELECT p.url, p.title, v.visit_date, v.visit_type = 2 FROM moz_historyvisits v
                JOIN moz_places p ON p.id = v.place_id
                WHERE p.hidden = 0 AND v.visit_date > \(after) AND v.visit_type NOT IN (0, 4, 7, 8, 9)
                ORDER BY v.visit_date DESC
                """, 0)
#if os(macOS)
        case .chromium:
            return chromiumVisitsQuery(handle, after: after)
#endif
        }
    }

    static func columns(_ handle: OpaquePointer, _ table: String) -> Set<String> {
        var columns = Set<String>()
        _ = query(handle, "PRAGMA table_info(\(table))") { columns.insert(text($0, 1)) }
        return columns
    }

    static let chromiumEpochOffset: Int64 = 11_644_473_600 * 1_000_000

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

    static func reading<T>(_ database: URL, _ body: (OpaquePointer) throws -> T?) throws -> T {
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
                    let file = URL(filePath: database.nativePath + suffix)
                    guard suffix.isEmpty || manager.fileExists(atPath: file.nativePath) else { continue }
                    try manager.copyItem(at: file, to: URL(filePath: copy.nativePath + suffix))
                }
            } catch {
                continue
            }
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            guard sqlite3_open_v2(copy.nativePath, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  let opened = handle else { continue }
            if let result = try body(opened) { return result }
        }
        throw Failure.unreadable
    }

    @discardableResult
    static func query(_ handle: OpaquePointer, _ sql: String, each: (OpaquePointer) -> Void) -> Int? {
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

    static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
}
