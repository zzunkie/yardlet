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

    func testViewsDoNotMakeTheAgentToolServiceBeforeItsLaunchReadEnds() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let storedProperty = try NSRegularExpression(pattern: #"^\s*(@\w+\s+)*(private\s+)?var\s+\w+\s*=\s*MacAgentToolService\.shared"#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n").map(String.init) {
                let range = NSRange(line.startIndex..., in: line)
                XCTAssertNil(storedProperty.firstMatch(in: line, range: range),
                             "\(file.lastPathComponent) makes the agent tool service when a view is made: \(line)")
                XCTAssertFalse(line.contains(".modifier(") && line.contains("MacAgentToolService.shared"),
                               "\(file.lastPathComponent) makes the agent tool service in a view body: \(line)")
                XCTAssertNil(line.range(of: #"controller\.vault\b"#, options: .regularExpression),
                               "\(file.lastPathComponent) reaches the vault before the launch read ends: \(line)")
            }
        }
    }

    func testContentTakesItsWidthFromTheScrollViewNotThePanelsWidthConstant() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient/Views")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let fixedWidth = try NSRegularExpression(pattern: #"\.frame\(\s*width:\s*[A-Z]\w*(\.\w+)*\.width\s*-"#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n").map(String.init) {
                XCTAssertNil(fixedWidth.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                             "\(file.lastPathComponent) sizes content from a panel's width constant: \(line)")
            }
        }
    }

    func testWindowsHandlersTakeTheirControlFromTheSenderNotAWeakWrapper() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient/WinUI")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let handler = try NSRegularExpression(pattern: #"\.addHandler\s*\{\s*\[([^\]]*)\]"#)
        let weakCapture = try NSRegularExpression(pattern: #"\bweak\s+(?!self\b)\w+"#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in handler.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let captures = String(text[range])
                XCTAssertNil(weakCapture.firstMatch(in: captures, range: NSRange(captures.startIndex..., in: captures)),
                             "\(file.lastPathComponent) holds a control weakly in an event handler: [\(captures)]")
            }
        }
    }
}
