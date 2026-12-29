import Foundation
import XCTest
@testable import YardletRemote

final class RemotePictureMessageTests: XCTestCase {
    private func frame(_ size: Int) -> RemoteEvent {
        var event = RemoteEvent(.tabFrame)
        event.seq = 51
        event.taskId = "4C1F"
        event.tabId = "a \"image\":\"tab\""
        event.frame = 3
        event.image = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 257) })
        event.mediaType = "image/jpeg"
        event.width = 1700
        event.height = 1300
        event.viewportWidth = 1133.5
        event.viewportHeight = 866.5
        return event
    }

    func testAPictureIsWrittenAsTheEncoderWritesIt() {
        for size in [0, 1, 2, 3, 90_001] {
            XCTAssertEqual(RemotePictureMessage.text(frame(size)), RemoteJSON.string(frame(size)), "\(size) bytes")
        }
    }

    func testAPictureIsReadWithTheRestOfItsMessage() {
        let event = frame(90_001)
        XCTAssertEqual(RemotePictureMessage.event(Data(RemoteJSON.string(event).utf8)), event)
    }
}
