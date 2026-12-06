import Foundation
import XCTest

final class ViewSourceLintTests: XCTestCase {
    func testEveryProminentButtonTakesTheAccent() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files where file.lastPathComponent != "ParityDesignSystem.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains(".buttonStyle(.borderedProminent)"),
                           "\(file.lastPathComponent) uses a prominent button without the accent")
        }
    }

    func testSheetsTakeEscapeAndReturnFromTheSharedShortcuts() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files where file.lastPathComponent != "MacShortcut.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for action in [".keyboardShortcut(.cancelAction)", ".keyboardShortcut(.defaultAction)"] {
                XCTAssertFalse(text.contains(action), "\(file.lastPathComponent) uses \(action)")
            }
        }
    }
}
