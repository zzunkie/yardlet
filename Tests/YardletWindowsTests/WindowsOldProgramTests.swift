import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsOldProgramTests: XCTestCase {
    func testALauncherWhosePackageIsGoneSaysSo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Yardlet-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shim = folder.appending(path: "claude.cmd")
        let text = "@ECHO off\r\nCALL :find_dp0\r\n\"%dp0%\\node_modules\\claude\\claude.exe\"   %*\r\n"
        try text.write(to: shim, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try NPMCommandShim.launch(shim, arguments: [], searchPath: "")) {
            XCTAssertEqual($0 as? NPMCommandShimError, .programGone("claude.cmd"))
            XCTAssertEqual($0.localizedDescription,
                           L10n.format("The program that %@ starts is gone. Install it again with npm.", "claude.cmd"))
        }
    }

    func testAMethodCodexLacksAsksForAnUpdate() {
        let words = L10n.string("This version of Codex doesn't know what Yardlet asked for. Update Codex in Settings › CLI Updates.")
        for (code, message) in [(Int64(-32601), "Method not found"),
                                (-32600, "Invalid request: unknown variant `thread/revert`, expected one of `initialize`")] {
            let failure = CodexRPCRequestFailure(requestID: 1, payload: .object([
                "code": .integer(code), "message": .string(message)]))
            XCTAssertEqual(failure.localizedDescription, words)
        }
        let other = CodexRPCRequestFailure(requestID: 1, payload: .object([
            "code": .integer(-32600), "message": .string("thread is busy")]))
        XCTAssertEqual(other.localizedDescription, "thread is busy")
    }
}
