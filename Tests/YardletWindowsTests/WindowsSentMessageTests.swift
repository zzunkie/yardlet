import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsSentMessageTests: XCTestCase {
    func testAMessageNamesTheElementsItCarried() throws {
        let comment = BrowserComment(pageURL: "https://example.com/a", target: "button \"Buy\"", selector: "#buy",
                                     html: "<button id=\"buy\">Buy</button>", x: 10, y: 20, viewportWidth: 800, viewportHeight: 600)
        let sent = DiffCommentPrompt.message(comments: [], browserComments: [comment], browserImageNumbers: [nil],
                                             request: "Make it blue")
        let prompt = try XCTUnwrap(CodexUserPrompt.parse(sent, harness: .claudeCode))
        XCTAssertEqual(prompt.request, "Make it blue")
        let chips = prompt.attachments.chips(imagePaths: [])
        XCTAssertEqual(chips.map(\.kind), [.annotations])
        XCTAssertEqual(chips.first?.title, BrowserComment.countTitle(1))
    }

    func testAMessageNamesItsFilesAndPlaces() {
        var carried = CodexPromptAttachments()
        carried.files = [CodexPromptAttachments.File(label: "a.swift 3-5", path: "C:\\work\\a.swift", startLine: 3, endLine: 5),
                         CodexPromptAttachments.File(label: "shot.png", path: "C:\\work\\shot.png", isImage: true)]
        carried.comments = [CodexPromptAttachments.Comment(path: "a.swift", lines: "7", body: "Rename\nthis")]
        carried.modes = [.review]
        let all = carried.chips(imagePaths: [])
        XCTAssertEqual(all.map(\.kind), [.file, .image, .comments])
        XCTAssertEqual(all[0].title, "a.swift")
        XCTAssertEqual(all[0].detail, "3-5")
        XCTAssertEqual(all[2].help, "a.swift:7 — Rename this")
        XCTAssertEqual(carried.chips(imagePaths: ["c:\\work\\shot.png"]).map(\.kind), [.file, .comments])
        XCTAssertEqual(carried.modeTitles, [L10n.string("Review mode")])
        XCTAssertTrue(CodexPromptAttachments().chips(imagePaths: []).isEmpty)
    }
}
