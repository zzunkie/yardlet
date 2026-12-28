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

    private func refusedModel() -> RemoteHostModel {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        model.showsSettings = true
        model.take(page("Old words"))
        model.unsavedInstructions = "Too long"
        XCTAssertFalse(model.instructionsWereAnswered("Too long", .failure("c1", RemoteError(.tooLarge))))
        return model
    }

    private func page(_ text: String) -> RemoteHostSettings {
        RemoteHostSettings(writable: true, values: [:], instructions: .init(text: text))
    }

    func testRefusedWordsStayInTheBoxAndAreNotSentAgain() {
        let model = refusedModel()
        XCTAssertNil(model.unsavedInstructions, "words the host refuses aren't sent again")
        model.commandError = nil
        model.take(page("Old words"))
        XCTAssertEqual(model.hostSettings?.instructions?.text, "Too long")
        XCTAssertEqual(model.commandError, L10n.string("The message is too long."), "the reason stays with them")
    }

    func testChangingRefusedWordsStartsFromWhatTheHostHolds() {
        let model = refusedModel()
        model.scheduleHostInstructionsSave("Shorter")
        XCTAssertNil(model.refusedInstructions)
        XCTAssertNil(model.commandError)
        XCTAssertEqual(model.unsavedInstructions, "Shorter")
        XCTAssertEqual(model.instructionsOnHost, ["Old words"])
        model.instructionsSaveTask?.cancel()
    }

    func testAChangeOnTheHostBesideRefusedWordsIsAskedAbout() {
        let notice = L10n.format(
            "The instructions on %@ were changed while it was away. Edit the text here to save yours, or close settings to keep the others.",
            "Host")
        let model = refusedModel()
        model.take(page("Changed there"))
        XCTAssertEqual(model.commandError, notice)
        XCTAssertEqual(model.hostSettings?.instructions?.text, "Too long", "the person's words stay")
        XCTAssertEqual(model.unsavedInstructions, "Too long")
        XCTAssertNil(model.instructionsSaveTask, "nothing is sent before the answer")
        model.commandError = nil
        model.take(page("Changed there"))
        XCTAssertEqual(model.commandError, notice, "the question stays until it is answered")
        model.scheduleHostInstructionsSave("Shorter")
        XCTAssertNil(model.commandError)
        XCTAssertEqual(model.instructionsOnHost, ["Changed there"])
        model.instructionsSaveTask?.cancel()

        let closed = refusedModel()
        closed.take(page("Changed there"))
        closed.closeSettings()
        XCTAssertNil(closed.unsavedInstructions)
        XCTAssertNil(closed.commandError)
        XCTAssertEqual(closed.hostSettings?.instructions?.text, "Changed there")
    }

    func testClosingSettingsGoesBackToTheHostsWords() {
        let model = refusedModel()
        model.closeSettings()
        XCTAssertNil(model.refusedInstructions)
        XCTAssertNil(model.commandError)
        XCTAssertEqual(model.hostSettings?.instructions?.text, "Old words")
    }

    func testASaveTheHostTakesEndsTheRefusal() {
        let model = refusedModel()
        var answer = RemoteResponse(re: "c2")
        answer.settingsPage = page("Shorter")
        XCTAssertTrue(model.instructionsWereAnswered("Shorter", answer))
        XCTAssertEqual(model.hostSettings?.instructions?.text, "Shorter")
    }
}
