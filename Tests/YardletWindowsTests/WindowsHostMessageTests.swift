import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostMessageTests: XCTestCase {
    func testAMessageSentAgainIsTheSameUntilItIsEdited() {
        let draft = TaskComposerDraft()
        draft.text = "Run the tests"
        let first = draft.messageID()
        XCTAssertEqual(draft.messageID(), first, "a host that took it before the connection went doesn't take it twice")
        draft.text = "Run the tests"
        XCTAssertEqual(draft.messageID(), first)

        draft.text = ""
        draft.text = "Run the tests"
        let typedAgain = draft.messageID()
        XCTAssertNotEqual(typedAgain, first, "the same words written anew are a new message")
        draft.attachments = [.localImage(URL(filePath: #"C:\pictures\a.png"#))]
        let withPicture = draft.messageID()
        XCTAssertNotEqual(withPicture, typedAgain)
        draft.hostMentions = [WorkspaceFileMatch(root: URL(filePath: #"C:\work"#), relativePath: "a.txt", isDirectory: false)]
        XCTAssertNotEqual(draft.messageID(), withPicture)
    }
}
