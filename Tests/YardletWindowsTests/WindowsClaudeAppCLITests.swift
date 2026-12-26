import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsClaudeAppCLITests: XCTestCase {
    func testTheClaudeAppsOwnCLIIsFoundAndLeftToTheAppToUpdate() throws {
        let home = URL(filePath: NSTemporaryDirectory()).appending(path: "yardlet-claude-app-\(UUID().uuidString)",
                                                                   directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        func write(_ text: String, to path: String) throws -> URL {
            let file = home.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            return file
        }
        let versions = "AppData/Roaming/Claude/claude-code/"
        let older = try write("MZ", to: versions + "2.1.283/claude.exe")
        let newest = try write("MZ", to: versions + "2.1.286/f2326db61802/claude.exe")
        _ = try write("", to: versions + "2.1.286/f2326db61802/.verified")
        _ = try write("MZ", to: versions + "2.1.287/unfinished/claude.exe")
        func paths(_ urls: [URL]) -> [String] { urls.map { PathRules.current.nativePath(of: $0).lowercased() } }
        XCTAssertEqual(paths(RuntimeSelectionStore.claudeDesktopCandidates(home: home)), paths([newest, older]))
        let removed = home.appending(path: versions + "2.1.284/0123/claude.exe")
        XCTAssertEqual(RuntimeRelocation.successor(of: removed, for: .claudeCode).map { paths([$0]) }, paths([newest]))
        XCTAssertEqual(CLIInstallDetector.detect(harness: .claudeCode, executable: newest), .appBundled(appName: "Claude"))
    }
}
