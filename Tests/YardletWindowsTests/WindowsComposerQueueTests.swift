import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsComposerQueueTests: XCTestCase {
    private func message(_ id: String, up: Bool = false, down: Bool = false, failed: Bool = false,
                         offers: Set<ComposerQueueRows.Action> = [.moveUp, .moveDown, .retry, .edit, .remove]) -> ComposerQueueRows.Row {
        let chip = ComposerQueueChip(icon: "clock", status: "", help: nil, send: nil, stopAndSend: nil, removeLabel: "",
                                     canMoveUp: up, canMoveDown: down)
        return .message(.init(id: id, title: id, hasFailed: failed, chip: chip, offers: offers))
    }

    func testTheKeyboardStaysWithItsMessageAndItsButton() {
        let rows = [message("b", down: true), message("a", up: true)]
        XCTAssertEqual(ComposerQueueRows.next(after: .moveUp, of: "message a", in: rows), .moveUp)
        XCTAssertEqual(ComposerQueueRows.next(after: .moveUp, of: "message b", in: rows), .moveDown)
        XCTAssertEqual(ComposerQueueRows.next(after: .remove, of: "message b", in: rows), .remove)
    }

    func testTheKeyboardLeavesTheQueueWithItsMessageOrItsButton() {
        let rows = [message("a")]
        XCTAssertNil(ComposerQueueRows.next(after: .remove, of: "message gone", in: rows))
        XCTAssertNil(ComposerQueueRows.next(after: .retry, of: "message a", in: rows), "Never on to a button that removes")
        XCTAssertNil(ComposerQueueRows.next(after: .moveUp, of: "message a", in: rows))
        XCTAssertNil(ComposerQueueRows.next(after: .resume, of: "paused", in: rows))
        XCTAssertEqual(ComposerQueueRows.next(after: .resume, of: "paused", in: [.paused] + rows), .resume)
    }

    func testAMessageShowsOnlyWhatItsPlaceAndItsHostOffer() {
        XCTAssertEqual(message("a", up: true, failed: true).buttons, [.moveUp, .retry, .edit, .remove])
        XCTAssertEqual(message("a", up: true, down: true, offers: [.moveUp, .moveDown]).buttons, [.moveUp, .moveDown])
    }
}
