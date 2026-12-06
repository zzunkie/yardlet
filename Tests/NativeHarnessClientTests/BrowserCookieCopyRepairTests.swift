import CSQLite
import Darwin
import Foundation
import XCTest
@testable import NativeHarnessClient

final class BrowserCookieCopyRepairTests: XCTestCase {
    private var folder: URL!
    private var root: URL { folder.appending(path: "Browser") }
    private var trash: URL { folder.appending(path: "Trash") }
    private let task = "Task-" + UUID().uuidString
    private let now = Date(timeIntervalSince1970: 1_792_900_000)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "BrowserCookieCopyRepairTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private typealias Row = (host: String, name: String, source: Int, partition: String)

    private func makeDatabase(_ profile: String, _ rows: [Row], scripted: Set<String> = [], journal: Bool = false) throws {
        let directory = root.appending(path: profile)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appending(path: "Cookies").path(percentEncoded: false), &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var sql = """
            CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, top_frame_site_key TEXT NOT NULL,
              name TEXT NOT NULL, value TEXT NOT NULL, encrypted_value BLOB NOT NULL, path TEXT NOT NULL,
              expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL, is_httponly INTEGER NOT NULL,
              last_access_utc INTEGER NOT NULL, has_expires INTEGER NOT NULL, is_persistent INTEGER NOT NULL,
              priority INTEGER NOT NULL, samesite INTEGER NOT NULL, source_scheme INTEGER NOT NULL,
              source_port INTEGER NOT NULL, last_update_utc INTEGER NOT NULL, source_type INTEGER NOT NULL,
              has_cross_site_ancestor INTEGER NOT NULL);
            CREATE UNIQUE INDEX cookies_unique_index ON cookies(host_key, top_frame_site_key, has_cross_site_ancestor,
              name, path, source_scheme, source_port);
            """
        for (index, row) in rows.enumerated() {
            sql += "INSERT INTO cookies VALUES(\(index), '\(row.host)', '\(row.partition)', '\(row.name)', '', X'00', '/', "
                + "0, 1, \(scripted.contains(row.name) ? 0 : 1), 0, 1, 1, 1, -1, 2, 443, 0, \(row.source), 0);"
        }
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        if journal { try Data().write(to: directory.appending(path: "Cookies-journal")) }
    }

    private func cookies(_ profile: String, in base: URL? = nil) -> [String] {
        let database = (base ?? root).appending(path: "\(profile)/Cookies")
        var handle: OpaquePointer?
        guard sqlite3_open(database.path(percentEncoded: false), &handle) == SQLITE_OK else { return [] }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(handle, "SELECT host_key, name FROM cookies ORDER BY host_key, name", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(String(cString: sqlite3_column_text(statement, 0)) + " " + String(cString: sqlite3_column_text(statement, 1)))
        }
        return rows
    }

    func testRemovesOnlyCopiedDomainCookiesPairedWithAHostOnlyOneAfterBackingUpAndOnce() throws {
        try makeDatabase("Default", [
            ("accounts.example.com", "signin", 1, ""), (".accounts.example.com", "signin", 3, ""),
            ("search.example.com", "pref", 2, ""), (".search.example.com", "pref", 2, ""),
            (".lone.example.com", "copied", 3, ""),
            ("x.example.com", "both", 3, ""), (".x.example.com", "both", 1, ""),
            ("y.example.com", "carried", 3, ""), (".y.example.com", "carried", 3, ""),
            ("w.example.net", "chips", 1, "https://a.test"), (".w.example.net", "chips", 3, "")
        ])
        try makeDatabase(task, [("accounts.example.com", "signin", 1, ""), (".accounts.example.com", "signin", 3, "")],
                         journal: true)
        try makeDatabase("Profile 1", [("a.example.com", "n", 1, ""), (".a.example.com", "n", 3, "")])
        try makeDatabase("Task-not-a-key", [("a.example.com", "n", 1, ""), (".a.example.com", "n", 3, "")])
        let untouched = cookies("Default").filter { $0 != ".accounts.example.com signin" && $0 != ".y.example.com carried" }

        let outcome = BrowserCookieCopyRepair.runOnce(root: root, trash: trash, now: now)
        XCTAssertEqual(outcome, .done(.init(ranAt: now, removed: ["Default": 2, task: 1], round: 4)))
        XCTAssertEqual(cookies("Default"), untouched)
        XCTAssertEqual(cookies(task), ["accounts.example.com signin"])
        XCTAssertEqual(cookies("Profile 1").count, 2, "only the default profile and task profiles")
        XCTAssertEqual(cookies("Task-not-a-key").count, 2)

        let backups = trash.appending(path: "Yardlet cookie backup \(BrowserCookieCopyRepair.backupTime(now))")
        XCTAssertEqual(cookies("Default", in: backups).count, 11)
        XCTAssertEqual(cookies(task, in: backups).count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backups.appending(path: "\(task)/Cookies-journal").path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backups.appending(path: "Profile 1").path(percentEncoded: false)))

        let record = try String(contentsOf: root.appending(path: BrowserCookieCopyRepair.recordName), encoding: .utf8)
        XCTAssertFalse(record.contains("example"))
        try FileManager.default.removeItem(at: root.appending(path: "Default"))
        try makeDatabase("Default", [("accounts.example.com", "signin", 1, ""), (".accounts.example.com", "signin", 3, "")])
        XCTAssertEqual(BrowserCookieCopyRepair.runOnce(root: root, trash: trash, now: now), .alreadyDone)
        XCTAssertEqual(cookies("Default").count, 2)

        let third = #"{"ranAt":"2026-10-26T16:13:05Z","removed":{"Default":6},"round":3}"#
        try Data(third.utf8).write(to: root.appending(path: BrowserCookieCopyRepair.recordName))
        XCTAssertEqual(BrowserCookieCopyRepair.runOnce(root: root, trash: trash, now: now),
                       .done(.init(ranAt: now, removed: ["Default": 1], round: 4)))
        XCTAssertEqual(cookies("Default"), ["accounts.example.com signin"])
    }

    func testLeavesEverythingAndRunsAgainWhenAHostHoldsTheProfilesOrTheBackupFails() throws {
        try makeDatabase("Default", [("accounts.example.com", "signin", 1, ""), (".accounts.example.com", "signin", 3, "")])
        let lock = root.appending(path: "SingletonLock").path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(atPath: lock, withDestinationPath: "host-\(getpid())")
        XCTAssertEqual(BrowserCookieCopyRepair.runOnce(root: root, trash: trash, now: now), .notFinished)
        XCTAssertEqual(cookies("Default").count, 2)

        try FileManager.default.removeItem(atPath: lock)
        try FileManager.default.createSymbolicLink(atPath: lock, withDestinationPath: "host-999999")
        try Data().write(to: trash)
        XCTAssertEqual(BrowserCookieCopyRepair.runOnce(root: root, trash: trash, now: now), .notFinished)
        XCTAssertEqual(cookies("Default").count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: BrowserCookieCopyRepair.recordName).path(percentEncoded: false)))

        try FileManager.default.removeItem(at: trash)
        XCTAssertEqual(BrowserCookieCopyRepair.runOnce(root: root, trash: trash, now: now),
                       .done(.init(ranAt: now, removed: ["Default": 1], round: 4)))
        XCTAssertEqual(cookies("Default"), ["accounts.example.com signin"])
    }

    func testJudgesTheOldCopysDomainCookiesAcrossProfiles() throws {
        let other = "Task-" + UUID().uuidString
        try makeDatabase("Default", [
            (".shop.example.com", "prb", 3, ""),
            (".shop.example.com", "npw", 3, ""),
            (".shop.example.com", "_ga", 3, ""),
            (".chat.example.com", "lang", 3, ""),
            (".chat.example.com", "d", 3, ""),
            (".bank.example.com", "device", 3, ""),
            ("shop.example.com", "cart", 3, "")
        ], scripted: ["_ga"])
        try makeDatabase(task, [("shop.example.com", "prb", 1, ""), (".shop.example.com", "prb", 3, ""),
                                (".shop.example.com", "npw", 3, "")])
        try makeDatabase(other, [("chat.example.com", "lang", 2, ""), (".chat.example.com", "d", 1, ""),
                                 ("bank.example.com", "session", 1, "")])

        XCTAssertEqual(BrowserCookieCopyRepair.runOnce(root: root, trash: trash, now: now),
                       .done(.init(ranAt: now, removed: ["Default": 3, task: 2], round: 4)))
        XCTAssertEqual(cookies("Default"), [".bank.example.com device", ".chat.example.com d", ".shop.example.com _ga",
                                            "shop.example.com cart"])
        XCTAssertEqual(cookies(task), ["shop.example.com prb"])
        XCTAssertEqual(cookies(other).count, 3)
    }
}
