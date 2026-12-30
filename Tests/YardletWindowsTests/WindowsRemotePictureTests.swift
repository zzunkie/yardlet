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

    private func message(_ pictures: [String]?, count: Int?, turn: String = "t1") -> RemoteItem {
        var item = RemoteItem(id: "message", turnId: turn, kind: .user)
        item.text = "Look at these"
        item.imageCount = count
        item.images = pictures?.map { RemoteImagePreview(data: Data($0.utf8), name: $0) }
        return item
    }

    private func names(_ conversation: RemoteConversationModel) -> [String?] {
        conversation.presentation.turns.flatMap { $0.prompt + $0.work + $0.answers }.flatMap { item -> [String?] in
            guard case let .userMessage(_, images) = item.kind else { return [] }
            return images.map { $0.url == nil ? nil : $0.name }
        }
    }

    func testPicturesStayWhenTheHostSendsTheMessageAgainWithoutItsPreviews() {
        let conversation = RemoteConversationModel(taskID: "A", harness: .codex, hostName: "Host")
        conversation.load([message(["a", "b"], count: 2)], cursor: nil, hasOlder: false)
        conversation.load([message(nil, count: 2)], cursor: nil, hasOlder: false)
        XCTAssertEqual(names(conversation), ["a", "b"])
        XCTAssertTrue(conversation.apply([.upsert(message(["b"], count: 2), after: nil)]))
        XCTAssertEqual(names(conversation), ["a", "b"], "one preview is made before the other")
        XCTAssertEqual(conversation.newestItems, [message(["a", "b"], count: 2)], "nothing more is held than before")

        let later = RemoteItem(id: "later", turnId: "t2", kind: .assistant)
        conversation.load([message(nil, count: 2), later], cursor: nil, hasOlder: false)
        conversation.load([later], cursor: "t:t2", hasOlder: true)
        XCTAssertEqual(names(conversation), ["a", "b"], "the turn before the page is kept")
        conversation.prepend([message(nil, count: 2)], cursor: nil, hasOlder: false)
        XCTAssertEqual(names(conversation), ["a", "b"])
    }

    private func result(_ blocks: [String]) -> RemoteItem {
        var item = RemoteItem(id: "call", turnId: "t1", kind: .activity)
        item.status = "completed"
        item.body = RemoteConversationBody()
        item.body?.mcp = blocks.map { name in
            name.hasPrefix("picture") ? .init(kind: "image", image: RemoteImagePreview(data: Data(name.utf8)))
                : .init(kind: "text", text: name)
        }
        return item
    }

    func testPicturesInAToolsResultStayWhenItComesAgainWithoutThem() {
        let conversation = RemoteConversationModel(taskID: "A", harness: .codex, hostName: "Host")
        let whole = result(["before", "picture 1", "between", "picture 2"])
        conversation.load([whole], cursor: nil, hasOlder: false)
        conversation.load([result(["before", "between"])], cursor: nil, hasOlder: false)
        XCTAssertEqual(conversation.newestItems, [whole])
        XCTAssertTrue(conversation.apply([.upsert(result(["before", "between", "picture 2"]), after: nil)]))
        XCTAssertEqual(conversation.newestItems, [whole], "one preview is made before the other")

        for changed in [result(["before", "other"]), result(["before"]), result(["before", "picture 3", "between"]), result([])] {
            conversation.load([whole], cursor: nil, hasOlder: false)
            conversation.load([changed], cursor: nil, hasOlder: false)
            XCTAssertEqual(conversation.newestItems, [changed])
        }
    }

    func testPicturesThatChangedOrWentAreNotKept() {
        let conversation = RemoteConversationModel(taskID: "A", harness: .codex, hostName: "Host")
        conversation.load([message(["a", "b"], count: 2)], cursor: nil, hasOlder: false)
        conversation.load([message(["c"], count: 2)], cursor: nil, hasOlder: false)
        XCTAssertEqual(names(conversation), ["c", nil])
        conversation.load([message(["a", "b"], count: 2)], cursor: nil, hasOlder: false)
        XCTAssertTrue(conversation.apply([.upsert(message(nil, count: 1), after: nil)]))
        XCTAssertEqual(names(conversation), [nil])
        conversation.load([message(["a"], count: 1)], cursor: nil, hasOlder: false)
        conversation.load([message(nil, count: nil)], cursor: nil, hasOlder: false)
        XCTAssertEqual(names(conversation), [])
    }
}
