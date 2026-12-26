import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsScheduleImportTests: XCTestCase {
    private var home = URL(filePath: NSTemporaryDirectory())

    override func setUpWithError() throws {
        home = URL(filePath: NSTemporaryDirectory()).appending(path: "yardlet-schedule-import-\(UUID().uuidString)",
                                                               directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ text: String, to path: String) throws -> URL {
        let file = home.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func native(_ url: URL) -> String { PathRules.current.nativePath(of: url) }

    private func writeSchedules(_ tasks: [[String: Any]]) throws {
        let data = try JSONSerialization.data(withJSONObject: ["scheduledTasks": tasks])
        _ = try write(String(decoding: data, as: UTF8.self),
                      to: "AppData/Roaming/Claude/claude-code-sessions/account/organization/scheduled-tasks.json")
    }

    private func claude() -> [ImportableSchedule] {
        OtherAppScheduleCatalog.read(home: home, claudeRoot: ClaudeDesktopSessionCatalog.defaultRoot(home: home)).claude
    }

    func testTheClaudeAppsSchedulesAreReadWithTheirWindowsPaths() throws {
        let skill = try write("---\r\nname: Morning check\r\nmodel: claude-sample\r\n---\r\nLook at the build.\r\n",
                              to: "elsewhere/morning/SKILL.md")
        _ = try write("Tidy up.", to: ".claude/scheduled-tasks/evening/SKILL.md")
        let work = home.appending(path: "work", directoryHint: .isDirectory)
        try writeSchedules([
            ["id": "morning", "cronExpression": "15 8 * * 1-5", "enabled": true, "filePath": native(skill), "cwd": native(work)],
            ["id": "evening", "displayName": "Evening", "cronExpression": "0 19 * * *", "enabled": false,
             "filePath": native(home.appending(path: "gone/SKILL.md"))],
            ["id": "far", "displayName": "Far", "cronExpression": "0 9 * * *", "enabled": true,
             "filePath": #"\\pc.invalid\share\SKILL.md"#],
            ["id": #"..\..\elsewhere\morning"#, "displayName": "Outside", "cronExpression": "0 9 * * *", "enabled": true]
        ])
        let found = claude()
        XCTAssertEqual(found.map(\.name), ["Morning check", "Evening", "Far", "Outside"])
        XCTAssertEqual(found.map(\.prompt), ["Look at the build.", "Tidy up.", nil, nil])
        XCTAssertEqual(found.map(\.canImport), [true, true, false, false])
        XCTAssertEqual(found.first?.model, "claude-sample")
        XCTAssertEqual(found.first?.workspacePath, native(work))
    }

    func testCodexAutomationsAreReadAndTheListSaysWhatEachDoes() throws {
        _ = try write(#"""
        version = 1
        id = "sample"
        kind = "cron"
        name = "Sample"
        prompt = "Look at the notes."
        status = "ACTIVE"
        rrule = "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=9;BYMINUTE=30"
        cwds = []
        """#, to: ".codex/automations/sample/automation.toml")
        let found = OtherAppScheduleCatalog.read(home: home, claudeRoot: home.appending(path: "none"))
        let item = try XCTUnwrap(found.codex.first)
        XCTAssertEqual(item.prompt, "Look at the notes.")
        var listing = ScheduleImportListing(claude: found.claude, codex: found.codex)
        let now = Date()
        XCTAssertEqual(listing.preselected(now: now), [item.id])
        XCTAssertEqual(listing.chosen([item.id]).map(\.id), [item.id])
        XCTAssertTrue(listing.detail(of: item, now: now).contains(L10n.string("Chat (no project)")))
        listing.imported = [item.id]
        XCTAssertEqual(listing.chosen([item.id]), [])
        XCTAssertEqual(listing.notes(on: item), [L10n.string("Already in Yardlet")])
    }
}
