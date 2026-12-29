import Foundation
import XCTest
@testable import YardletRemote

final class WindowsPictureMessageTests: XCTestCase {
    private var picture: Data { Data((0..<90_001).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 257) }) }

    private func frame(_ image: Data?) -> RemoteEvent {
        var event = RemoteEvent(.tabFrame)
        event.seq = 51
        event.taskId = "4C1F"
        event.tabId = "a \"image\":\"tab\""
        event.frame = 3
        event.image = image
        event.mediaType = "image/jpeg"
        event.width = 1700
        event.height = 1300
        event.viewportWidth = 1133.5
        event.viewportHeight = 866.5
        return event
    }

    private func inbound(_ text: String) -> RemoteEvent? {
        guard case let .event(event)? = RemoteHostConnection.decode(Data(text.utf8)) else { return nil }
        return event
    }

    func testAPictureIsWrittenAsBefore() {
        for size in [0, 1, 2, 3, 90_001] {
            let event = frame(picture.prefix(size))
            XCTAssertEqual(RemotePictureMessage.text(event), RemoteJSON.string(event), "\(size) bytes")
        }
        XCTAssertNil(RemotePictureMessage.text(frame(nil)))
        var other = RemoteEvent(.taskRailChanged)
        other.image = picture
        XCTAssertNil(RemotePictureMessage.text(other))
    }

    func testAPictureIsReadWithTheRestOfItsMessage() {
        let event = frame(picture)
        XCTAssertEqual(RemotePictureMessage.event(Data(RemoteJSON.string(event).utf8)), event)
        XCTAssertEqual(inbound(RemoteJSON.string(event)), event)
        let part = Data("xx".utf8) + Data(RemoteJSON.string(event).utf8)
        XCTAssertEqual(RemotePictureMessage.event(part.dropFirst(2)), event)
    }

    func testAMessageWrittenAnotherWayIsStillRead() throws {
        let event = frame(picture)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let escaped = String(decoding: try encoder.encode(event), as: UTF8.self)
        XCTAssertTrue(escaped.contains("\\/"))
        XCTAssertNil(RemotePictureMessage.event(Data(escaped.utf8)))
        XCTAssertEqual(inbound(escaped), event)

        let last = #"{"tabId":"b","event":"tabFrame","frame":1,"image":"AQID"}"#
        XCTAssertNil(RemotePictureMessage.event(Data(last.utf8)))
        XCTAssertEqual(inbound(last)?.image, Data([1, 2, 3]))
        XCTAssertNil(inbound(frame(nil).imageless)?.image)
        XCTAssertEqual(inbound(frame(nil).imageless)?.frame, 3)
    }

    func testABrokenPictureMessageIsNoEvent() {
        let text = RemoteJSON.string(frame(Data([1, 2, 3])))
        for broken in [String(text.dropLast(1)), text.replacingOccurrences(of: "AQID", with: "A*ID"),
                       String(text.prefix(text.range(of: "AQID")!.upperBound.utf16Offset(in: text)))] {
            XCTAssertNil(RemotePictureMessage.event(Data(broken.utf8)))
            XCTAssertNil(inbound(broken))
        }
    }
}

private extension RemoteEvent {
    var imageless: String { RemoteJSON.string(self) }
}
