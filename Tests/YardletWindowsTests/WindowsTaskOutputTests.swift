import Foundation
@testable import NativeHarnessClient
import XCTest

final class WindowsTaskOutputTests: XCTestCase {
    func testABackgroundTasksOutputIsReadWhereClaudeCodeWritesItOnWindows() throws {
        let root = try XCTUnwrap(ClaudeTaskOutputReader.defaultRoots.last)
        XCTAssertEqual(root.lastPathComponent, "claude")
        let session = UUID().uuidString.lowercased()
        let project = root.appending(path: "yardlet-test-\(session.prefix(8))", directoryHint: .isDirectory)
        let folder = project.appending(path: session, directoryHint: .isDirectory)
            .appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        let file = folder.appending(path: "b7task.output")
        try Data("first line\n".utf8).write(to: file)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        try writer.write(contentsOf: Data("still running\n".utf8))

        let output = ClaudeTaskOutputReader().read(taskID: "b7task", sessionID: session)
        XCTAssertEqual(output?.text, "first line\nstill running\n")
        XCTAssertEqual(output?.isTruncated, false)
    }
}
