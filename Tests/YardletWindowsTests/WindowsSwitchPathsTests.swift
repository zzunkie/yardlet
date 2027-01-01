import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsSwitchPathsTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-switch-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func conversation(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "session.jsonl", directoryHint: .notDirectory)
        let lines = [
            #"{"type":"session","version":3,"id":"s","timestamp":"2026-12-01T00:00:00Z"}"#,
            #"{"type":"message","id":"a","parentId":null,"timestamp":"2026-12-01T00:00:01Z","#
                + #""message":{"role":"user","content":"Hello"}}"#
        ]
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        return file
    }

    func testAPiConversationIsReadFromItsFile() throws {
        let file = try conversation(in: root)
        XCTAssertTrue(PiSessionFileReader.isSessionFile(file.nativePath))
        let read = try PiSessionFileReader.read(sessionFile: URL(filePath: file.nativePath))
        XCTAssertEqual(read.map(\.content), [.user(text: "Hello")])
    }

    func testAPiConversationWithALongPathIsReadToo() throws {
        let part = String(repeating: "d", count: 90)
        let file = try conversation(in: root.appending(path: "\(part)/\(part)/\(part)", directoryHint: .isDirectory))
        XCTAssertGreaterThan(file.nativePath.utf16.count, 260)
        XCTAssertEqual(try PiSessionFileReader.read(sessionFile: file).count, 1)
    }

    func testAMuseExportIsReadFromItsFile() throws {
        let file = root.appending(path: "export.json", directoryHint: .notDirectory)
        try Data("{}".utf8).write(to: file)
        XCTAssertEqual(MuseSessionExportReader.readExport(at: file), Data("{}".utf8))
        XCTAssertNil(MuseSessionExportReader.readExport(at: root))
    }

    func testASessionKeepsItsPlaceInWindowsPaths() {
        let program = URL(filePath: #"C:\Tools\claude.exe"#)
        let place = TaskStorageLocation(scope: .native, connection: nil, runtimeExecutableURL: program,
                                        workspaceURL: URL(filePath: #"C:\work\app"#, directoryHint: .isDirectory))
        XCTAssertEqual(place.runtimeExecutablePath, #"C:\Tools\claude.exe"#)
        XCTAssertEqual(place.workspacePath, #"C:\work\app"#)
        let again = TaskStorageLocation(scope: .native, connection: nil, runtimeExecutableURL: place.runtimeExecutableURL,
                                        workspaceURL: URL(filePath: place.workspacePath, directoryHint: .isDirectory))
        XCTAssertEqual(again, place)
    }

    func testTheNextAgentGetsWindowsPathsOfChangedFiles() {
        XCTAssertEqual(TurnScopedChangedFiles.absolute("Sources/a.swift", root: #"C:\work\app"#),
                       #"C:\work\app\Sources\a.swift"#)
        XCTAssertEqual(TurnScopedChangedFiles.absolute(#"C:\work\app\b.swift"#, root: #"C:\work\app"#),
                       #"C:\work\app\b.swift"#)
    }

    private func question(_ attachments: [ConversationArchiveAttachment]) -> ConversationArchiveItem {
        ConversationArchiveItem(sequence: 1, taskID: UUID(), itemKey: "a", version: 1, orderKey: 1, position: 0,
                                kind: .userMessage, timestamp: Date(timeIntervalSince1970: 1), isFinal: true,
                                payload: .init(text: "Look at these", attachments: attachments))
    }

    func testAnAttachmentsPlaceIsGivenTheWayWindowsWritesIt() {
        let places: [(String, String)] = [
            ("/C:/work/my app/a.png", #"C:\work\my app\a.png"#), (#"C:\work\a.png"#, #"C:\work\a.png"#),
            ("https://example.com/a.png", "https://example.com/a.png"), ("a.png", "a.png"), ("/tmp/a.png", "/tmp/a.png")
        ]
        for (stored, expected) in places {
            XCTAssertEqual(ConversationArchiveAttachment(location: stored, name: "a.png").programLocation, expected, stored)
        }
        XCTAssertNil(ConversationArchiveAttachment(name: "a.png").programLocation)
    }

    func testThePicturesOfTheLastMessageAreFoundOnWindows() {
        let item = question([
            .init(location: "/C:/work/one.png", name: "one.png"), .init(location: #"D:\two"#, name: "two", mimeType: "image/png"),
            .init(location: #"C:\work\notes.txt"#, name: "notes.txt"),
            .init(location: "https://example.com/web.png", name: "web.png")
        ])
        XCTAssertEqual(HarnessSwitchContext.lastMessageImages(in: [item], isFile: { _ in true }), [#"C:\work\one.png"#, #"D:\two"#])
    }

    func testTheRecordNamesAnAttachmentByItsWindowsPath() {
        let carried = HarnessSwitchContext.carried(
            archive: [question([.init(location: "/C:/work/one.png", name: "one.png")])], returningAfter: nil,
            changedFiles: [], from: .claudeCode, to: .codex, mode: .full, isImage: { _ in true })
        XCTAssertTrue(carried.text.contains(#"C:\work\one.png"#), carried.text)
        XCTAssertFalse(carried.text.contains("/C:/"), carried.text)
        XCTAssertEqual(carried.carry.imagePaths, [#"C:\work\one.png"#])
    }

    func testOnlyAPictureThatIsStillThereIsAttachedAgain() throws {
        let kept = root.appending(path: "a b.png", directoryHint: .notDirectory)
        try Data([1]).write(to: kept)
        let gone = root.appending(path: "gone.png", directoryHint: .notDirectory)
        let folder = root.appending(path: "folder.png", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let attached = HarnessSwitchImages.toAttach([kept.nativePath, gone.nativePath, folder.nativePath])
        XCTAssertEqual(attached.map(\.nativePath), [kept.nativePath])
    }

    func testAPictureOnAPlaceThatDoesNotAnswerIsLeftOut() async {
        let here = #"C:\work\a.png"#, away = #"Z:\b.png"#, silent = #"Y:\c.png"#
        let isQuick: @Sendable (URL) -> Bool = { $0.nativePath.hasPrefix("C:") }
        let found = await HarnessSwitchImages.inReach([here, away, silent], isQuick: isQuick, look: { place in
            guard place.nativePath.hasPrefix("Y:") else { return true }
            Thread.sleep(forTimeInterval: 1)
            return true
        }, within: .milliseconds(200))
        XCTAssertEqual(found.first, here)
        XCTAssertFalse(found.contains(silent))
        let asked = await HarnessSwitchImages.inReach([here], isQuick: isQuick, look: { _ in
            XCTFail("a quick drive is not asked ahead")
            return false
        })
        XCTAssertEqual(asked, [here])
        let refused = await HarnessSwitchImages.inReach([away], isQuick: isQuick, look: { _ in false })
        XCTAssertEqual(refused, [])
    }
}
