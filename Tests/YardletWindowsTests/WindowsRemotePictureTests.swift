import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class WindowsRemotePictureTests: XCTestCase {
    private actor Addresses {
        private(set) var all: [String] = []
        func add(_ url: URL) { all.append(url.absoluteString) }
    }

    private func call(_ pictures: [Data], files: [URL] = []) -> ConversationItem {
        var tool = ConversationTool(kind: .mcp, name: "draw")
        tool.images = files.map(TranscriptImageAttachment.init(url:))
        tool.mcpResult = CodexMCPResultProjection(result: .array(pictures.map {
            .object(["type": .string("image"), "data": .string($0.base64EncodedString()), "mimeType": .string("image/png")])
        }))
        let source = ConversationItemSource.transcript(
            TranscriptEntry(id: UUID(), createdAt: .distantPast, content: .user(text: "")))
        return ConversationItem(id: "call", kind: .tool(tool), phase: .completed, source: source)
    }

    func testAnInlinePictureIsMadeFromTheSameAddressAndSentAsItsPreview() async throws {
        let pictures = (0..<6).map { Data("picture \($0)".utf8) }
        let item = call(pictures + [pictures[0]])
        let asked = RemoteConversationProjection.bodyPictures(item, workspaceURL: nil)
        XCTAssertEqual(asked, pictures.prefix(4).map { .inline($0, mimeType: "image/png") })
        let addresses = Addresses()
        let previews = RemoteImagePreviews { url, _ in
            await addresses.add(url)
            return Data(url.absoluteString.utf8.suffix(4))
        }
        let ready = expectation(description: "previews")
        ready.expectedFulfillmentCount = 4
        previews.onReady = { _ in ready.fulfill() }
        let asker = RemoteImagePreviews.Asker(taskID: UUID(), turnID: "turn")
        for picture in asked + asked { XCTAssertNil(previews.preview(picture, for: asker)) }
        await fulfillment(of: [ready], timeout: 20)
        let expected = pictures.prefix(4).map { "data:image/png;base64,\($0.base64EncodedString())" }
        let made = await addresses.all
        XCTAssertEqual(Set(made), Set(expected))
        XCTAssertEqual(made.count, 4)
        var full = RemoteConversationProjection.Full()
        for picture in asked { full.previews[picture] = previews.preview(picture, for: asker) }
        let body = try XCTUnwrap(RemoteConversationProjection.body(item, full: full, workspaceURL: nil))
        XCTAssertEqual(body.mcp?.compactMap(\.image?.data), expected.map { Data($0.utf8.suffix(4)) })
    }

    func testPicturesOfOneSizeWithOneBeginningAreNotMixedUp() {
        let beginning = Data(repeating: 7, count: 4_096)
        let first = RemotePicture.inline(beginning + Data([1]), mimeType: "image/png")
        let second = RemotePicture.inline(beginning + Data([2]), mimeType: "image/png")
        let previews: [RemotePicture: Int] = [first: 1, second: 2, .inline(beginning + Data([1]), mimeType: "image/gif"): 3]
        XCTAssertEqual(previews.count, 3)
        XCTAssertEqual(previews[first], 1)
        XCTAssertEqual(previews[second], 2)
    }
}
