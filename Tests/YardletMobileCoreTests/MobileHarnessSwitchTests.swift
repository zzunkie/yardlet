import Foundation
import XCTest
import YardletMobileCore
import YardletRemote

final class MobileHarnessSwitchTests: XCTestCase {
    private func fixtureState(_ name: String) throws -> RemoteHarnessSwitchState {
        let messages = try XCTUnwrap(MobileContract.json("fixtures/wire/harness-switch.json")["messages"] as? [[String: Any]])
        let message = try XCTUnwrap(messages.first { $0["name"] as? String == name }, name)
        let response = try MobileContract.decode(RemoteResponse.self, message["json"])
        return try XCTUnwrap(response.composerState?.harnessSwitch, name)
    }

    private func state(_ stage: String, carry: RemoteHarnessSwitchCarry? = nil, isReturn: Bool? = nil,
                       choices: [RemoteHarnessSwitchChoice] = []) -> RemoteHarnessSwitchState {
        RemoteHarnessSwitchState(stage: stage, id: "s1", originHarness: "claude-code", originName: "Claude Code",
                                 targetHarness: "codex", targetName: "Codex", isReturn: isReturn, carry: carry,
                                 choices: choices)
    }

    func testStagesOfferWhatTheProtocolSaysAndUnknownWordsReadAsNone() {
        let cases: [(String, MobileHarnessSwitchStage, waits: Bool, blocks: Bool, chooses: Bool)] = [
            ("none", .none, false, false, true), ("planned", .planned, true, false, true),
            ("prepared", .prepared, true, false, true), ("sending", .sending, true, true, false),
            ("uncertain", .uncertain, true, true, false), ("deliveredWithoutReply", .deliveredWithoutReply, true, false, false),
            ("somethingNew", .none, false, false, true),
        ]
        for (word, stage, waits, blocks, chooses) in cases {
            let state = state(word)
            XCTAssertEqual(state.phase, stage, word)
            XCTAssertEqual(state.waits, waits, word)
            XCTAssertEqual(state.blocksSending, blocks, word)
            XCTAssertEqual(state.takesChoices, chooses, word)
        }
    }

    func testChoicesHideMissingHarnessesAndBlockUnknownReasons() throws {
        let prepared = try fixtureState("state while prepared")
        XCTAssertEqual(prepared.phase, .prepared)
        XCTAssertEqual(prepared.shownChoices.map(\.harness), ["claude-code", "codex", "opencode"])
        XCTAssertEqual(prepared.shownChoices.map(\.isChoosable), [true, false, true])
        XCTAssertTrue(prepared.offersAnotherHarness)
        XCTAssertEqual(prepared.shownChoices.first?.lowestLimit?.remainingPercent, 0)

        let blockers: [(String?, MobileHarnessSwitchBlock?)] = [
            (nil, nil), ("signIn", .signIn), ("limit", .limit), ("terminal", .terminal), ("newReason", .other),
        ]
        for (word, block) in blockers {
            let choice = RemoteHarnessSwitchChoice(harness: "codex", harnessName: "Codex", blocker: word)
            XCTAssertEqual(choice.block, block, word ?? "nil")
            XCTAssertEqual(choice.isChoosable, word == nil, word ?? "nil")
        }
        let blocked = state("none", choices: [
            RemoteHarnessSwitchChoice(harness: "claude-code", harnessName: "Claude Code", current: true),
            RemoteHarnessSwitchChoice(harness: "codex", harnessName: "Codex", blocker: "limit"),
        ])
        XCTAssertFalse(blocked.offersAnotherHarness)
        XCTAssertFalse(state("sending", choices: prepared.choices).offersAnotherHarness)
    }

    func testTheBarCountsOnlyThePersonsLeftOutMessages() {
        let replies = state("prepared", carry: RemoteHarnessSwitchCarry(mode: "full", userMessages: 74, agentReplies: 11,
                                                                        omittedAgentReplies: 142, changedFiles: 4))
        XCTAssertEqual(replies.bar, .goesAlong)
        XCTAssertEqual(replies.summary?.userMessages, 74)
        XCTAssertEqual(replies.summary?.changedFiles, 4)
        XCTAssertEqual(replies.summary?.omittedUserMessages, 0)
        XCTAssertEqual(replies.notes, [])

        let people = state("prepared", carry: RemoteHarnessSwitchCarry(mode: "short", userMessages: 300, omittedUserMessages: 18,
                                                                       attachedImages: 2, omitsTerminalTurns: true))
        XCTAssertEqual(people.mode, .short)
        XCTAssertEqual(people.summary?.omittedUserMessages, 18)
        XCTAssertEqual(people.notes, [.terminalTurnsLeftOut, .olderMessagesLeftOut(18), .imagesAttached(2)])

        let paths = state("prepared", carry: RemoteHarnessSwitchCarry(mode: "full", attachedImages: 2, imagesAsPaths: true))
        XCTAssertEqual(paths.notes, [.imagesAsPaths])

        let nothing = state("prepared", carry: RemoteHarnessSwitchCarry(mode: "none", userMessages: 3))
        XCTAssertEqual(nothing.bar, .staysBehind)
        XCTAssertNil(nothing.summary)
        XCTAssertEqual(nothing.notes, [.nothingGoes])

        XCTAssertEqual(state("prepared", carry: RemoteHarnessSwitchCarry(mode: "later")).mode, .full)
        XCTAssertEqual(state("prepared", isReturn: true).bar, .onlySince)
        XCTAssertEqual(state("planned").notes, [])
    }

    func testAPreviewCountsOnlyForTheSwitchAndModeItWasAskedFor() {
        let prepared = state("prepared", carry: RemoteHarnessSwitchCarry(mode: "short"))
        XCTAssertTrue(prepared.previewMatches(RemoteHarnessSwitchPreview(id: "s1", mode: "short", text: "x")))
        XCTAssertFalse(prepared.previewMatches(RemoteHarnessSwitchPreview(id: "s1", mode: "full", text: "x")))
        XCTAssertFalse(prepared.previewMatches(RemoteHarnessSwitchPreview(id: "s0", mode: "short", text: "x")))
        XCTAssertTrue(state("prepared").previewMatches(RemoteHarnessSwitchPreview(id: "s1", text: "")))
    }

    func testWordsSkipTheQueueWhileASwitchWaitsAndAnUndoneMessageFillsOnlyAnEmptyDraft() {
        XCTAssertTrue(MobileHarnessSwitchRules.queuesWords(queues: true, wordsOnly: true, state: nil))
        XCTAssertTrue(MobileHarnessSwitchRules.queuesWords(queues: true, wordsOnly: true, state: state("none")))
        XCTAssertFalse(MobileHarnessSwitchRules.queuesWords(queues: true, wordsOnly: true, state: state("prepared")))
        XCTAssertFalse(MobileHarnessSwitchRules.queuesWords(queues: true, wordsOnly: true, state: state("deliveredWithoutReply")))
        XCTAssertFalse(MobileHarnessSwitchRules.queuesWords(queues: true, wordsOnly: false, state: nil))

        XCTAssertEqual(MobileHarnessSwitchRules.returnedDraft("Use plan A", into: " \n"), "Use plan A")
        XCTAssertNil(MobileHarnessSwitchRules.returnedDraft("Use plan A", into: "Something else"))
        XCTAssertNil(MobileHarnessSwitchRules.returnedDraft("", into: ""))
        XCTAssertNil(MobileHarnessSwitchRules.returnedDraft(nil, into: ""))
    }

    func testAnUnansweredMessageRepeatsOnlyAfterTheHostSaysNoSwitchWaits() {
        let tried = MobileQueuedMessage(id: "m", taskID: "t", text: "x", writtenAt: Date(), tried: true)
        let fresh = MobileQueuedMessage(id: "n", taskID: "t", text: "x", writtenAt: Date())
        XCTAssertTrue(MobileHarnessSwitchRules.asksBeforeRepeating(tried, hostSwitches: true))
        XCTAssertFalse(MobileHarnessSwitchRules.asksBeforeRepeating(tried, hostSwitches: false))
        XCTAssertFalse(MobileHarnessSwitchRules.asksBeforeRepeating(fresh, hostSwitches: true))
        XCTAssertFalse(MobileHarnessSwitchRules.mayRepeat(after: nil))
        XCTAssertFalse(MobileHarnessSwitchRules.mayRepeat(after: RemoteComposerState(harnessSwitch: state("planned"))))
        XCTAssertFalse(MobileHarnessSwitchRules.mayRepeat(after: RemoteComposerState(harnessSwitch: state("uncertain"))))
        XCTAssertTrue(MobileHarnessSwitchRules.mayRepeat(after: RemoteComposerState(harnessSwitch: state("none"))))
        XCTAssertTrue(MobileHarnessSwitchRules.mayRepeat(after: RemoteComposerState()))
    }
}
