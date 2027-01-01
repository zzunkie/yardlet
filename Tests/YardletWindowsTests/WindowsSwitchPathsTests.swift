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
}
