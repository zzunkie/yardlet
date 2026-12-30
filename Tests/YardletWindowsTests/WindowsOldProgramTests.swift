import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsOldProgramTests: XCTestCase {
    func testMuseCodeIsLookedForOnThePathLikeTheOthers() throws {
        let home = URL(filePath: "C:/Users/someone", directoryHint: .isDirectory)
        func folders(_ harness: HarnessKind) -> [String] {
            RuntimeSelectionStore.candidates(for: harness, home: home).map { $0.deletingLastPathComponent().nativePath }
        }
        let muse = folders(.museCode)
        XCTAssertEqual(muse.first, "C:\\Users\\someone\\.local\\bin")
        XCTAssertTrue(Set(muse).isSuperset(of: folders(.codex).filter { !$0.contains("ChatGPT.app") }))
    }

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

    @MainActor
    func testALauncherWhosePackageIsGoneIsNotInstalled() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Yardlet-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appending(path: "node_modules/claude/claude.exe")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        let shim = folder.appending(path: "claude.cmd"), other = folder.appending(path: "other.cmd")
        let text = "@ECHO off\r\nCALL :find_dp0\r\n\"%dp0%\\node_modules\\claude\\claude.exe\"   %*\r\n"
        try text.write(to: shim, atomically: true, encoding: .utf8)
        try "@echo off\r\nother run %*\r\n".write(to: other, atomically: true, encoding: .utf8)
        try Data().write(to: program)

        let suite = "Yardlet-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtimes = RuntimeSelectionStore(defaults: defaults, candidates: { $0 == .claudeCode ? [shim] : [] })
        XCTAssertEqual(runtimes.selectedURL(for: .claudeCode)?.lastPathComponent, "claude.cmd")
        XCTAssertEqual(RuntimeSelectionStore.installs([shim, other], for: .claudeCode).count, 2)

        try FileManager.default.removeItem(at: program)
        XCTAssertNil(runtimes.selectedURL(for: .claudeCode))
        XCTAssertEqual(RuntimeSelectionStore.installs([shim, other], for: .claudeCode).map(\.lastPathComponent), ["other.cmd"])
    }

    func testALauncherThatCannotStartStandsBehindOneThatCan() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Yardlet-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let foreign = folder.appending(path: "claude.cmd"), program = folder.appending(path: "claude.exe")
        try "@echo off\r\nother run %*\r\n".write(to: foreign, atomically: true, encoding: .utf8)
        try Data().write(to: program)
        XCTAssertEqual(RuntimeSelectionStore.startableFirst([foreign, program], searchPath: ""), [program, foreign])
        XCTAssertEqual(RuntimeSelectionStore.startableFirst([program, foreign], searchPath: ""), [program, foreign])
        XCTAssertEqual(RuntimeSelectionStore.startableFirst([foreign], searchPath: ""), [foreign])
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
