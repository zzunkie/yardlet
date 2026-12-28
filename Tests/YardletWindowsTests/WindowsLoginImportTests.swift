import CSQLite
import Foundation
import WebView2Core
import XCTest
@testable import NativeHarnessClient

final class WindowsLoginImportTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory
    private var running: [OpaquePointer] = []
    private let now = Date()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "가져오기 \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for handle in running { sqlite3_close(handle) }
        running = []
        try? FileManager.default.removeItem(at: root)
    }

    private func keepOpen(_ file: URL, _ statements: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(file.nativePath, &handle) == SQLITE_OK, let opened = handle else { throw CocoaError(.fileWriteUnknown) }
        running.append(opened)
        let start = "PRAGMA locking_mode = EXCLUSIVE; PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;"
        guard sqlite3_exec(opened, start + statements, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    private func millis(_ seconds: Double) -> Int64 { Int64(now.addingTimeInterval(seconds).timeIntervalSince1970 * 1_000) }

    private func makeFirefox(in roaming: URL, name: String = "일") throws {
        let folder = roaming.appending(path: "Mozilla/Firefox"), profile = folder.appending(path: "Profiles/b.work")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appending(path: "Profiles/a.empty"), withIntermediateDirectories: true)
        try Data("""
            [Install308046B0AF4A39CB]\r\nDefault=Profiles/b.work\r\nLocked=1\r\n\r\n[Profile1]\r\nName=default\r\nIsRelative=1\r
            Path=Profiles/a.empty\r\nDefault=1\r\n\r\n[Profile0]\r\nName=\(name)\r\nIsRelative=1\r\nPath=Profiles/b.work\r\n
            """.utf8).write(to: folder.appending(path: "profiles.ini"))
        let later = millis(3_600)
        try keepOpen(profile.appending(path: "cookies.sqlite"), """
            PRAGMA user_version = 17;
            CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT,
              host TEXT, path TEXT, expiry INTEGER, lastAccessed INTEGER, isSecure INTEGER, isHttpOnly INTEGER, sameSite INTEGER);
            INSERT INTO moz_cookies (originAttributes, name, value, host, path, expiry, lastAccessed, isSecure, isHttpOnly, sameSite)
            VALUES ('', 'SID', 'host only', 'accounts.example.com', '/', \(later), 5, 1, 1, 2),
              ('', 'pref', 'domain', '.example.com', '/', \(later), 4, 0, 0, 256),
              ('', 'cross', 'none', '.example.com', '/a', \(later), 4, 1, 0, 0),
              ('^userContextId=1', 'SID', 'container', 'accounts.example.com', '/', \(later), 9, 1, 1, 2),
              ('', 'old', 'expired', '.example.com', '/', \(millis(-60)), 9, 1, 1, 0),
              ('', 'other', 'not chosen', 'www.other.test', '/', \(later), 8, 1, 1, 0);
            """)
        let hour = Int64(now.addingTimeInterval(-3_600).timeIntervalSince1970 * 1_000_000)
        try keepOpen(profile.appending(path: "places.sqlite"), """
            CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT, hidden INTEGER);
            CREATE TABLE moz_historyvisits (id INTEGER PRIMARY KEY, place_id INTEGER, visit_date INTEGER, visit_type INTEGER);
            INSERT INTO moz_places VALUES (1, 'https://example.com/home', '첫 쪽', 0);
            INSERT INTO moz_historyvisits VALUES (1, 1, \(hour), 2);
            """)
    }

    private func files(in folder: URL) throws -> [String: Int] {
        let paths = try FileManager.default.subpathsOfDirectory(atPath: folder.nativePath)
        return Dictionary(uniqueKeysWithValues: try paths.map { path in
            let size = try FileManager.default.attributesOfItem(atPath: folder.appending(path: path).nativePath)[.size]
            return (path, (size as? NSNumber)?.intValue ?? 0)
        })
    }

    private func environment(_ values: [String: URL]) -> [String: String] { values.mapValues(\.nativePath) }

    func testFirefoxsSignInsAreReadWhileItRuns() throws {
        try makeFirefox(in: root)
        let before = try files(in: root)
        let found = BrowserLoginImport.findOnThisPC(environment(["YARDLET_QA_FIREFOX": root]))
        XCTAssertEqual(found.choices.map(\.title), ["Firefox · 일"], "a profile with no cookies is left out")
        let profile = try XCTUnwrap(found.profiles.first)
        XCTAssertEqual(try BrowserLoginImport.sites(in: profile, now: now).map(\.domain), ["other.test", "example.com"], "the last used first")
        let cookies = try BrowserLoginImport.firefoxCookies(in: profile, sites: ["example.com"], now: now)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: cookies.map { ($0.name, $0.sameSite) }), ["SID": 3, "pref": 0, "cross": 1])
        XCTAssertEqual(cookies.first { $0.name == "SID" }, BrowserImportedCookie(
            name: "SID", value: "host only", domain: "accounts.example.com", path: "/", secure: true, httpOnly: true, sameSite: 3,
            priority: 0, expires: millis(3_600) * 1_000 + BrowserLoginImport.chromiumEpochOffset))
        XCTAssertEqual(try BrowserLoginImport.history(in: profile, since: nil, now: now).pages.map(\.title), ["첫 쪽"])
        XCTAssertEqual(try files(in: root), before, "nothing is written beside Firefox's own files")
    }

    func testFirefoxFromTheStoreIsFoundBesideTheUsualOne() throws {
        let roaming = root.appending(path: "Roaming"), local = root.appending(path: "Local")
        try makeFirefox(in: roaming, name: "설치")
        try makeFirefox(in: local.appending(path: "Packages/Mozilla.Firefox_n80bbvh6b1yt2/LocalCache/Roaming"), name: "스토어")
        XCTAssertEqual(BrowserLoginImport.findOnThisPC(environment(["APPDATA": roaming, "LOCALAPPDATA": local])).choices.map(\.title),
                       ["Firefox · 설치", "Firefox · 스토어"])
        XCTAssertTrue(BrowserLoginImport.findOnThisPC(environment(["APPDATA": local])).choices.isEmpty)
        XCTAssertTrue(BrowserLoginImport.findOnThisPC([:]).choices.isEmpty)
    }

    func testACookieTakesWebView2sShape() {
        var cookie = BrowserImportedCookie(name: "a", value: "b", domain: ".example.com", path: "/", secure: true, httpOnly: false,
                                           sameSite: 0, priority: 0)
        XCTAssertNil(WebPageCookies.expires(cookie, now: now), "it ends with the browser")
        cookie.expires = 1_800_000_000 * 1_000_000 + BrowserLoginImport.chromiumEpochOffset
        XCTAssertEqual(WebPageCookies.expires(cookie, now: Date(timeIntervalSince1970: 1_799_999_000)), 1_800_000_000)
        XCTAssertEqual(WebPageCookies.expires(cookie, now: Date(timeIntervalSince1970: 1_000)), 1_000 + WebPageCookies.longestLife)
        XCTAssertEqual((0...3).map(WebPageCookies.sameSite), [.lax, CoreWebView2CookieSameSiteKind.none, .lax, .strict])
    }

    func testACookieOnItsWayOutIsNotCountedAsTakenIn() {
        let old = WebPageCookies.Place(name: "old", domain: ".example.com", path: "/")
        let kept = WebPageCookies.Place(name: "SID", domain: ".example.com", path: "/")
        let new = WebPageCookies.Place(name: "SID", domain: "accounts.example.com", path: "/")
        let cookies = [kept, new].map {
            BrowserImportedCookie(name: $0.name, value: "b", domain: $0.domain, path: $0.path, secure: true, httpOnly: false,
                                  sameSite: 0, priority: 0)
        }
        XCTAssertEqual(WebPageCookies.count([old, kept, new], replacing: [old, kept], with: cookies), 2)
        XCTAssertEqual(WebPageCookies.count([kept, new], replacing: [old, kept], with: cookies), 2)
        XCTAssertEqual(WebPageCookies.count([old], replacing: [old], with: []), 0)
    }

    @MainActor
    func testChosenSitesGoIntoTheTasksProfile() async throws {
        try makeFirefox(in: root)
        let host = StandInHost(), client = BrowserHostClient { host }, task = UUID()
        let named = BrowserTabProfile(key: "A", kind: .named), addresses = BrowserAddressHistory(file: nil)
        client.addressHistory = addresses
        client.profileForSession = { _ in named }
        client.profileSummary = { _ in BrowserProfileSummary(kind: .named, name: "일") }
        let request = client.loginImportRequest(forSession: task, page: "https://accounts.example.com/a", suffixes: .bundled)
        XCTAssertEqual(request.site, "example.com")
        XCTAssertEqual(request.scope, .named("일"))
        XCTAssertEqual(client.loginImportProfiles(forSession: task), [named])
        let profile = try XCTUnwrap(BrowserLoginImport.findOnThisPC(environment(["YARDLET_QA_FIREFOX": root])).profiles.first)
        func bring(_ history: Bool) async throws -> String {
            try await client.importFromBrowser(profile, sites: ["example.com"], history: history, into: [named], cookies: {
                try BrowserLoginImport.firefoxCookies(in: profile, sites: ["example.com"])
            })
        }
        let notice = try await bring(true)
        XCTAssertEqual(notice, L10n.format("Imported the sign-in for %@ from %@.", "example.com", "Firefox") + " "
                       + L10n.format("Imported 1 page of visit history from %@.", "Firefox"))
        XCTAssertEqual(host.imports.map(\.cookies), [3])
        XCTAssertEqual(host.imports.map(\.profile), [named])
        XCTAssertEqual(Array(addresses.pages.keys), ["https://example.com/home"])
        host.answer = -1
        do {
            _ = try await bring(false)
            XCTFail("the browser took nothing")
        } catch {
            XCTAssertEqual(error as? BrowserLoginImport.Failure, .hostDidNotAnswer)
        }
    }
}

@MainActor
private final class StandInHost: BrowserHostConnection {
    var eventHandler: ((BrowserHostEvent) -> Void)?
    var answer: Int?
    private(set) var imports: [(profile: BrowserTabProfile?, cookies: Int)] = []

    func send(_ command: BrowserHostCommand) {
        guard case .importCookies(let request, let profile, _, let cookies) = command else { return }
        imports.append((profile, cookies.count))
        eventHandler?(.cookiesImported(request: request, count: answer ?? cookies.count))
    }

    func terminate() {}
}
