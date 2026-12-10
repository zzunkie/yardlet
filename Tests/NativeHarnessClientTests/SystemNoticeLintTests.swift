import Foundation
import XCTest

final class SystemNoticeLintTests: XCTestCase {
    private static let owner = "Sources/NativeHarnessClient/Domain/YardletSystemNotice.swift"
    private static let noticeWords = ["from where you left off", "handed them with browser_handoff",
                                      "declined the browser_handoff"]
    private static let literalInput = try! NSRegularExpression(pattern: #"HarnessUserInput\(text:\s*"(?!/)"#)

    func testOnlyTheSystemNoticeWritesWordsOnThePersonsBehalf() throws {
        let root = WindowlessRender.repositoryRoot
        let sources = root.appending(path: "Sources")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let path = String(file.path.dropFirst(root.path.count + 1))
            let text = try String(contentsOf: file, encoding: .utf8)
            checked += 1
            if path != Self.owner {
                for words in Self.noticeWords {
                    XCTAssertFalse(text.contains(words),
                                   "\(path) writes “\(words)”: send a YardletSystemNotice so the conversation draws it "
                                       + "as Yardlet's line, not as the person's message.")
                }
            }
            XCTAssertNil(Self.literalInput.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                         "\(path) sends literal words as the person's input; use HarnessUserInput(YardletSystemNotice).")
        }
        XCTAssertGreaterThan(checked, 100)
    }
}
