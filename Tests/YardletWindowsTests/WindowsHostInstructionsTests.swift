import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostInstructionsTests: XCTestCase {
    func testWordsTypedWhileAHostIsAwayAreKept() async {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        model.scheduleHostInstructionsSave("Typed while away")
        let isSaved = await model.saveHostInstructions("Typed while away")
        XCTAssertFalse(isSaved)
        XCTAssertEqual(model.unsavedInstructions, "Typed while away")
        model.closeSettings()
        XCTAssertEqual(model.unsavedInstructions, "Typed while away", "they are sent once the host is back")
    }

    func testAnAwayHostsInstructionsSayTheyAreNotSavedYet() {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        XCTAssertNil(model.awayInstructionsNote)
        model.hostSettings = RemoteHostSettings(writable: true, values: [:])
        XCTAssertTrue(model.awayInstructionsNote?.contains("Host") == true)
    }

    func testTypingAgainAfterAChangeOnTheHostSavesOverWhatItHoldsNow() {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        model.scheduleHostInstructionsSave("Typed while away")
        XCTAssertTrue(model.checksHostInstructions, "what the host holds is read before they are sent")
        model.checksHostInstructions = false
        model.changedHostInstructions = "Changed there"
        model.scheduleHostInstructionsSave("Typed again")
        XCTAssertNil(model.changedHostInstructions)
        XCTAssertEqual(model.instructionsOnHost, ["Changed there"])
        model.changedHostInstructions = "Changed there"
        model.checksHostInstructions = true
        model.commandError = L10n.format(
            "The instructions on %@ were changed while it was away. Edit the text here to save yours, or close settings to keep the others.",
            model.name)
        model.closeSettings()
        XCTAssertNil(model.commandError, "the question is answered once settings are closed")
        XCTAssertFalse(model.checksHostInstructions, "the next words are sent without waiting for a read")
        XCTAssertNil(model.unsavedInstructions, "the host keeps its own words")
        XCTAssertNil(model.changedHostInstructions)
    }
}
