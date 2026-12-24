import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsAppImportTests: XCTestCase {
    private var root = URL(filePath: NSTemporaryDirectory())

    override func setUpWithError() throws {
        root = URL(filePath: NSTemporaryDirectory()).appending(path: "yardlet-app-import-\(Foundation.UUID().uuidString)",
                                                               directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeFolder(_ path: String) throws -> URL {
        let folder = root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func same(_ left: URL, _ right: URL) -> Bool {
        ProjectSidebarPresentation.folderKey(for: left) == ProjectSidebarPresentation.folderKey(for: right)
    }

    func testTheClaudeAppsFolderIsFoundWhereWindowsKeepsIt() throws {
        let roaming = root.appending(path: "AppData/Roaming/Claude", directoryHint: .isDirectory)
        XCTAssertTrue(same(OtherAppFolders.claude(home: root), roaming))
        let packaged = try makeFolder("AppData/Local/Packages/Claude_check/LocalCache/Roaming/Claude")
        XCTAssertTrue(same(OtherAppFolders.claude(home: root), packaged))
        _ = try makeFolder("AppData/Roaming/Claude")
        XCTAssertTrue(same(OtherAppFolders.claude(home: root), roaming))
        XCTAssertTrue(same(ClaudeDesktopSessionCatalog.defaultRoot(home: root), roaming.appending(path: "claude-code-sessions")))
        XCTAssertTrue(same(NativeMCPApp.vscode.file(home: root), root.appending(path: "AppData/Roaming/Code/User/mcp.json")))
    }

    private func write(_ name: String, in folder: URL, daysAgo: Double) throws {
        let file = folder.appending(path: name)
        try Data("{}".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysAgo * 86_400)],
                                              ofItemAtPath: file.path(percentEncoded: false))
    }

    func testOfTwoClaudeAppFoldersTheOneInUseIsTaken() throws {
        let roaming = try makeFolder("AppData/Roaming/Claude")
        let packaged = try makeFolder("AppData/Local/Packages/Claude_check/LocalCache/Roaming/Claude")
        try write("claude_desktop_config.json", in: roaming, daysAgo: 0)
        try write("config.json", in: packaged, daysAgo: 2)
        XCTAssertTrue(same(OtherAppFolders.claude(home: root), packaged))
        XCTAssertTrue(same(ClaudeDesktopSessionCatalog.defaultRoot(home: root), packaged.appending(path: "claude-code-sessions")))
        try write("config.json", in: roaming, daysAgo: 3)
        XCTAssertTrue(same(OtherAppFolders.claude(home: root), packaged))
        try write("config.json", in: roaming, daysAgo: 1)
        XCTAssertTrue(same(OtherAppFolders.claude(home: root), roaming))
        for folder in [roaming, packaged] {
            XCTAssertTrue(ChatWorkspaces.isChat(folder.appending(path: "scratch-workspaces/a/b"), home: root))
        }
    }

    func testASessionOfTheClaudeAppIsReadWithItsWindowsFolder() throws {
        let work = try makeFolder("work")
        let folder = try makeFolder("AppData/Roaming/Claude/claude-code-sessions/org/account")
        let id = "8c2f64f6-0fd1-4a6e-8f1c-0a4de7a7b001"
        let native = work.path(percentEncoded: false).split(separator: "/").joined(separator: "\\")
        let session: [String: Any] = ["cliSessionId": id, "cwd": native, "title": "Find the leak", "permissionMode": "default"]
        try JSONSerialization.data(withJSONObject: session).write(to: folder.appending(path: "local_one.json"))
        let found = ClaudeDesktopSessionCatalog.sessions(in: ClaudeDesktopSessionCatalog.defaultRoot(home: root))
        XCTAssertEqual(found.map(\.cliSessionID), [id])
        XCTAssertEqual(found.first?.title, "Find the leak")
        XCTAssertTrue(try same(XCTUnwrap(found.first).workspaceURL, work))
    }

    private func register(_ processID: Int32, _ session: String, started: String?, domain: String? = nil) throws {
        var value: [String: Any] = ["pid": processID, "sessionId": session, "entrypoint": "claude-desktop"]
        if let started { value["procStart"] = started }
        if let domain { value["pidDomain"] = domain }
        let folder = try makeFolder("config/sessions")
        try JSONSerialization.data(withJSONObject: value).write(to: folder.appending(path: "\(session).json"))
    }

    func testAConversationGoesToTheClosestProjectAboveItsFolder() {
        let home = URL(filePath: #"C:\Users\person"#, directoryHint: .isDirectory)
        func folder(_ path: String) -> URL { URL(filePath: #"C:\Users\person\"# + path, directoryHint: .isDirectory) }
        let roots = [home, folder("Work"), folder(#"work\app"#), folder(#"work\apple"#)]
        func closest(_ path: String) -> URL? {
            ConversationImportPlacement.nearestEnclosing(folder(path), in: roots, home: home)
        }
        XCTAssertEqual(closest(#"WORK\App\Sources"#), roots[2])
        XCTAssertEqual(closest(#"work\other"#), roots[1])
        XCTAssertNil(closest("Work"))
        XCTAssertNil(closest("elsewhere"))
    }

    func testARunningProcessHoldsItsConversation() throws {
        let me = Int32(bitPattern: GetCurrentProcessId()), config = root.appending(path: "config")
        let start = try XCTUnwrap(ClaudeConversationCatalog.startTicks(of: me))
        try register(me, "ONE", started: String(start), domain: "win32:pc")
        try register(me, "two", started: String(start - 600_000_000))
        try register(me, "three", started: nil)
        try register(me, "four", started: String(start), domain: "linux:pc")
        try register(0x7FFF_FFF0, "five", started: String(start))
        try Data("not json".utf8).write(to: config.appending(path: "sessions/six.json"))
        XCTAssertEqual(ClaudeConversationCatalog.runningSessionIDs(configDirectory: config), ["one", "three"])
        XCTAssertEqual(ClaudeConversationCatalog.runningSessionIDs(configDirectory: root), [])
    }

    func testWhatYardletStartedDoesNotCount() {
        func entry(_ id: Int32, _ parent: Int32) -> ProcessTableEntry {
            ProcessTableEntry(processID: id, parentID: parent, startMicroseconds: 0)
        }
        let table = [entry(10, 1), entry(20, 10), entry(30, 20), entry(40, 0), entry(50, 50)]
        XCTAssertTrue(ClaudeConversationCatalog.isDescendant(30, of: 10, in: table))
        XCTAssertFalse(ClaudeConversationCatalog.isDescendant(10, of: 10, in: table))
        XCTAssertFalse(ClaudeConversationCatalog.isDescendant(40, of: 10, in: table))
        XCTAssertFalse(ClaudeConversationCatalog.isDescendant(50, of: 10, in: table))
    }

    func testConversationsAreGroupedByProjectWithChatsLast() {
        func conversation(_ id: String, _ days: Double) -> ImportableConversation {
            ImportableConversation(harness: .codex, providerSessionID: id, title: id, workspaceURL: root,
                                   updatedAt: Date(timeIntervalSince1970: days * 86_400), isOpenElsewhere: false)
        }
        let all = [conversation("old", 1), conversation("chat", 9), conversation("new", 5), conversation("other", 3)]
        let one = ConversationImportDestination(id: "one", name: "One"), two = ConversationImportDestination(id: "two", name: "Two")
        let places = [all[0].id: one, all[1].id: .chats, all[2].id: one, all[3].id: two]
        let groups = OtherAppImportGroup.groups(all, destinations: places)
        XCTAssertEqual(groups.map(\.destination.id), ["one", "two", "chats"])
        XCTAssertEqual(groups.first?.conversations.map(\.providerSessionID), ["new", "old"])
    }
}
