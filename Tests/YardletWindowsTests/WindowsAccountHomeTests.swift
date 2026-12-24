import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsAccountHomeTests: XCTestCase {
    private var root: URL!
    private let fileManager = FileManager.default

    override func setUp() async throws {
        root = fileManager.temporaryDirectory.appending(path: "yardlet-계정-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? fileManager.removeItem(at: root)
    }

    private func exists(_ url: URL) -> Bool { fileManager.fileExists(atPath: url.path(percentEncoded: false)) }

    private func write(_ text: String, to url: URL) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func defaultFolder() throws -> URL {
        let primary = root.appending(path: "home/.claude", directoryHint: .isDirectory)
        for file in ["projects/C--work/one.jsonl", "skills/mine/SKILL.md", "sessions/a.json", "cache/b", "settings.json",
                     ".credentials.json"] {
            try write("{}", to: primary.appending(path: file))
        }
        return primary
    }

    func testANewClaudeFolderSharesTheDefaultFoldersContents() throws {
        let primary = try defaultFolder()
        let home = root.appending(path: "connections/A/claude-code", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: home.appending(path: "sessions"), withIntermediateDirectories: true)
        let before = ClaudeAccountHome.plan(home: home, primary: primary)
        XCTAssertEqual(before.links, ["projects"] + (FileLinks.linksFiles ? ["settings.json"] : []) + ["skills"])
        XCTAssertEqual(before.unlinkable, FileLinks.linksFiles ? [] : ["settings.json"])
        XCTAssertEqual(before.emptyFolders, ["sessions"])

        try ClaudeAccountHome.prepareNewHome(home, primary: primary)
        for name in ["projects", "skills", "sessions"] {
            XCTAssertNotNil(FileLinks.destination(at: home.appending(path: name).path(percentEncoded: false)), name)
        }
        XCTAssertNil(FileLinks.destination(at: primary.appending(path: "projects").path(percentEncoded: false)))
        try write("{}", to: home.appending(path: "projects/C--work/two.jsonl"))
        XCTAssertTrue(exists(primary.appending(path: "projects/C--work/two.jsonl")), "Both logins write to one folder")
        let after = ClaudeAccountHome.plan(home: home, primary: primary)
        XCTAssertFalse(after.hasChanges)
        XCTAssertTrue(after.sharesConversations)

        try ClaudeAccountHome.unlinkShared(home: home)
        XCTAssertFalse(exists(home.appending(path: "projects")))
        XCTAssertTrue(exists(primary.appending(path: "projects/C--work/one.jsonl")))
        XCTAssertTrue(exists(primary.appending(path: "skills/mine/SKILL.md")))
    }

    func testFoldersWithContentAndOtherLinksStay() throws {
        let primary = try defaultFolder()
        let home = root.appending(path: "other", directoryHint: .isDirectory)
        try write("{}", to: home.appending(path: "projects/C--work/two.jsonl"))
        let elsewhere = root.appending(path: "elsewhere", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileLinks.make(at: home.appending(path: "skills").path(percentEncoded: false),
                           to: elsewhere.path(percentEncoded: false))
        let plan = ClaudeAccountHome.plan(home: home, primary: primary)
        XCTAssertEqual(plan.kept, ["projects"])
        XCTAssertEqual(plan.linkedElsewhere, ["skills"])
        XCTAssertFalse(plan.sharesConversations)
        try ClaudeAccountHome.apply(plan, home: home, primary: primary)
        XCTAssertTrue(exists(home.appending(path: "projects/C--work/two.jsonl")))
        XCTAssertNil(FileLinks.destination(at: home.appending(path: "projects").path(percentEncoded: false)))
    }

    func testSigningOutAndDeletingKeepsTheDefaultFolder() async throws {
        let primary = try defaultFolder()
        let store = ProviderConnectionStore(fileURL: root.appending(path: "provider-connections.json"))
        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": primary.nativePath]
        store.accountsRoot = root.appending(path: "connections", directoryHint: .isDirectory)
        var trashed: [URL] = []
        store.moveToTrash = { url in
            trashed.append(url)
            try FileManager.default.removeItem(at: url)
        }
        let made = try AccountAddition(harness: .claudeCode, name: " Work ").save(to: store)
        XCTAssertEqual(made.name, "Work")
        XCTAssertTrue(store.canSignOutAndDelete(made))
        XCTAssertTrue(store.keepsConversationsInDefaultFolder(made))

        let search = ExecutableLookup.current.searchPath(in: ProcessInfo.processInfo.environment)
        try XCTSkipIf(ExecutableLookup.current.find("node", inSearchPath: search) == nil, "npm's launcher needs Node.js")
        let log = root.appending(path: "signed-out")
        let logPath = String(decoding: try JSONEncoder().encode(log.nativePath), as: UTF8.self)
        func program(exit code: Int) throws -> URL {
            try write("""
                require('fs').appendFileSync(\(logPath), process.env.CLAUDE_CONFIG_DIR + ' ' + process.argv.slice(2).join(' ') + '\\n');
                process.exit(\(code));
                """, to: root.appending(path: "node_modules/claude-\(code)/cli.js"))
            let launcher = root.appending(path: "claude-\(code).cmd")
            try write("@node \"%~dp0\\node_modules\\claude-\(code)\\cli.js\" %*\r\n", to: launcher)
            return launcher
        }
        do {
            try await store.signOutAndDelete(made, executableURL: try program(exit: 1))
            XCTFail("A failed sign-out must not delete")
        } catch {}
        XCTAssertEqual(store.connections, [made])
        XCTAssertTrue(trashed.isEmpty)

        try await store.signOutAndDelete(made, executableURL: try program(exit: 0))
        XCTAssertTrue(store.connections.isEmpty)
        XCTAssertEqual(trashed.count, 1)
        let home = try XCTUnwrap(made.homePath)
        XCTAssertFalse(exists(URL(filePath: home)))
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), String(repeating: "\(URL(filePath: home).nativePath) auth logout\n", count: 2))
        XCTAssertTrue(exists(primary.appending(path: "projects/C--work/one.jsonl")))
    }

    func testFindsLoginsInTheHomeFolder() throws {
        let primary = try defaultFolder()
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        try write(#"{"oauthAccount":{"emailAddress":"work@example.test","organizationName":"Example Team"}}"#,
                  to: home.appending(path: ".claude-work/.claude.json"))
        try FileLinks.make(at: home.appending(path: ".claude-work/projects").path(percentEncoded: false),
                           to: primary.appending(path: "projects").path(percentEncoded: false))
        try write("{}", to: home.appending(path: ".codex_personal/auth.json"))
        try fileManager.createDirectory(at: home.appending(path: ".claude-empty"), withIntermediateDirectories: true)
        let found = AccountHomeDiscovery.find(saved: [], defaults: [.claudeCode: primary, .codex: home.appending(path: ".codex")],
                                              environment: [:], homeURL: home)
        XCTAssertEqual(found.map(\.harness), [.claudeCode, .codex])
        XCTAssertEqual(found.first?.title, "work@example.test (Example Team)")
        XCTAssertEqual(found.first?.keepsOwnHistory, false)
        XCTAssertEqual(found.last?.source, .homeFolder)
        XCTAssertEqual(found.first?.connection.environment["CLAUDE_CONFIG_DIR"], home.appending(path: ".claude-work").nativePath)
        XCTAssertEqual(found.last?.connection.environment["CODEX_HOME"], home.appending(path: ".codex_personal").nativePath)
    }

    func testABackgroundCheckLooksBesideItsOwnFoldersInsteadOfTheHomeFolder() {
        let home = URL(filePath: #"C:\Users\dana"#, directoryHint: .isDirectory)
        let claude = #"C:\checks\run\claude"#, codex = #"C:\checks\other\codex"#
        let check = ["YARDLET_QA_BACKGROUND": "1"]
        func searched(_ environment: [String: String]) -> String {
            AccountHomeDiscovery.searchedHome(home, environment: environment).nativePath
        }
        XCTAssertEqual(searched(["CLAUDE_CONFIG_DIR": claude, "CODEX_HOME": codex]), #"C:\Users\dana"#)
        XCTAssertEqual(searched(check), #"C:\Users\dana"#)
        XCTAssertEqual(searched(check.merging(["CLAUDE_CONFIG_DIR": claude, "CODEX_HOME": codex]) { $1 }), #"C:\checks\run"#)
        XCTAssertEqual(searched(check.merging(["CLAUDE_CONFIG_DIR": "", "CODEX_HOME": codex]) { $1 }), #"C:\checks\other"#)
    }
}
