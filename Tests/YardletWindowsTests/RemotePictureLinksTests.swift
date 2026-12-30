import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

final class RemotePictureLinksTests: XCTestCase {
    func testAPictureIsWrittenOutOnce() throws {
        let links = RemotePictureLinks(limit: 2)
        let first = Data(repeating: 1, count: 300), second = Data(repeating: 2, count: 300), third = Data([3])
        let link = try XCTUnwrap(links.link(to: first, type: "image/jpeg"))
        XCTAssertEqual(link.absoluteString, "data:image/jpeg;base64,\(first.base64EncodedString())")
        XCTAssertEqual(links.link(to: first, type: "image/jpeg"), link)
        XCTAssertEqual(links.made, 1)
        XCTAssertNotEqual(links.link(to: first, type: "image/png"), link)
        XCTAssertNotEqual(links.link(to: second, type: "image/jpeg"), link)
        XCTAssertEqual(links.made, 3)
        _ = links.link(to: third, type: "image/jpeg")
        _ = links.link(to: third, type: "image/jpeg")
        XCTAssertEqual(links.made, 4)
        XCTAssertEqual(links.link(to: first, type: "image/jpeg"), link)
        XCTAssertEqual(links.made, 5, "only the last ones are held")
    }

    func testATurnThatGrowsKeepsThePicturesItHas() {
        var message = RemoteItem(id: "m", turnId: "t", kind: .user)
        message.text = "Look at this"
        message.images = [RemoteImagePreview(data: Data("picture \(UUID().uuidString)".utf8), name: "a.jpg")]
        message.imageCount = 1
        var answer = RemoteItem(id: "a", turnId: "t", kind: .assistant)
        let before = RemotePictureLinks.shared.made
        for length in 1...5 {
            answer.text = String(repeating: "a", count: length)
            let turn = RemoteTurnProjection.turn([message, answer], turnID: "t", details: [:], hostName: "Host")
            let pictures = turn.prompt.flatMap { item -> [TranscriptImageAttachment] in
                if case let .userMessage(_, images) = item.kind { images } else { [] }
            } + turn.work.flatMap { item -> [TranscriptImageAttachment] in
                if case let .userMessage(_, images) = item.kind { images } else { [] }
            }
            XCTAssertEqual(pictures.count, 1)
        }
        XCTAssertEqual(RemotePictureLinks.shared.made, before + 1)
    }
}
