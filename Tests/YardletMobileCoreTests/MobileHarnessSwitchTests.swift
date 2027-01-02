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

    private func state(_ stage: String, carry: RemoteHarnessSwitchCarry? = nil, isReturn: Bool? = nil, failed: Bool? = nil,
                       choices: [RemoteHarnessSwitchChoice] = []) -> RemoteHarnessSwitchState {
        RemoteHarnessSwitchState(stage: stage, id: "s1", originHarness: "claude-code", originName: "Claude Code",
                                 targetHarness: "codex", targetName: "Codex", isReturn: isReturn, failed: failed, carry: carry,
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

    func testAPlannedSwitchCanBeCancelledByChoosingTheOriginAndRetriedOnlyOnceItFailed() {
        func choices(current: String) -> [RemoteHarnessSwitchChoice] {
            ["claude-code", "codex", "opencode", "kiro-cli"].map {
                RemoteHarnessSwitchChoice(harness: $0, harnessName: $0, current: $0 == current ? true : nil,
                                          blocker: $0 == "kiro-cli" ? "signIn" : nil)
            }
        }
        func choosable(_ state: RemoteHarnessSwitchState) -> [String] {
            state.choices.filter(state.canChoose).map(\.harness)
        }
        XCTAssertEqual(choosable(state("planned", choices: choices(current: "claude-code"))), ["claude-code", "opencode"])
        XCTAssertEqual(choosable(state("planned", failed: true, choices: choices(current: "claude-code"))),
                       ["claude-code", "codex", "opencode"])
        let planned = state("planned", choices: choices(current: "claude-code"))
        XCTAssertEqual(planned.choices.filter(planned.isSelected).map(\.harness), ["codex"])
        let plannedFailed = state("planned", failed: true, choices: choices(current: "claude-code"))
        XCTAssertEqual(plannedFailed.choices.filter(plannedFailed.isSelected).map(\.harness), ["codex"])
        let prepared = state("prepared", choices: choices(current: "codex"))
        XCTAssertEqual(prepared.choices.filter(prepared.isSelected).map(\.harness), ["codex"])
        let idle = state("none", choices: choices(current: "claude-code"))
        XCTAssertEqual(idle.choices.filter(idle.isSelected).map(\.harness), ["claude-code"])
        XCTAssertEqual(choosable(prepared), ["claude-code", "opencode"])
        XCTAssertEqual(choosable(idle), ["codex", "opencode"])
        for stage in ["sending", "uncertain", "deliveredWithoutReply"] {
            XCTAssertEqual(choosable(state(stage, choices: choices(current: "codex"))), [], stage)
        }
    }

    func testOpenTasksAreReadAgainWhenASnapshotTurnsTheirFlagsOnAfterTheyLoaded() {
        let rereads = MobileHarnessSwitchRules.rereads
        XCTAssertEqual(rereads((false, true), (false, true), true, false), MobileTaskRereads(settings: true, composer: true))
        XCTAssertEqual(rereads((true, true), (true, true), true, false), MobileTaskRereads(settings: false, composer: true))
        XCTAssertEqual(rereads((true, true), (true, true), true, true), MobileTaskRereads(settings: false, composer: false))
        XCTAssertEqual(rereads((true, true), (true, true), false, false), MobileTaskRereads(settings: false, composer: false))
        XCTAssertEqual(rereads((true, false), (true, false), false, false), MobileTaskRereads(settings: false, composer: false))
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
        XCTAssertEqual(nothing.notes, [])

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
        XCTAssertEqual(MobileHarnessSwitchRules.returnedDraft("Use plan A", into: ""), "Use plan A")
        XCTAssertEqual(MobileHarnessSwitchRules.returnedDraft("Use plan A", into: "Something else"),
                       "Use plan A\n\nSomething else")
        XCTAssertNil(MobileHarnessSwitchRules.returnedDraft("", into: ""))
        XCTAssertNil(MobileHarnessSwitchRules.returnedDraft("", into: "Something else"))
        XCTAssertNil(MobileHarnessSwitchRules.returnedDraft(nil, into: ""))
        XCTAssertNil(MobileHarnessSwitchRules.returnedDraft(nil, into: "Something else"))
    }

    func testLatestUsageLimitCardTracksOnlyTheActiveLimitAndSkipsTrailingBackgroundOrQueuedTurns() {
        func header(_ turnID: String, status: String = "completed", switchMark: RemoteHarnessSwitchMark? = nil) -> RemoteItem {
            var item = RemoteItem(id: "turn:\(turnID)", turnId: turnID, kind: .turn)
            item.status = status
            item.switchMark = switchMark
            return item
        }
        func user(_ id: String, turnID: String, sender: String? = nil, queued: Bool? = nil) -> RemoteItem {
            var item = RemoteItem(id: id, turnId: turnID, kind: .user)
            item.text = "hi"
            item.sender = sender.map { RemoteSender(kind: $0) }
            item.queued = queued
            return item
        }
        func limit(_ id: String, turnID: String, inWork: Bool? = nil) -> RemoteItem {
            var item = RemoteItem(id: id, turnId: turnID, kind: .error)
            item.errorKind = "usageLimit"
            item.inWork = inWork
            return item
        }
        func activity(_ id: String, turnID: String, inWork: Bool? = nil) -> RemoteItem {
            var item = RemoteItem(id: id, turnId: turnID, kind: .activity)
            item.inWork = inWork
            return item
        }

        let mark = RemoteHarnessSwitchMark(id: "m1", harness: "codex", harnessName: "Codex", hasHandoff: true)
        let firstLimitTurn = [user("u1", turnID: "t1"), header("t1", status: "failed"), limit("lim-1", turnID: "t1")]
        XCTAssertEqual(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [firstLimitTurn]), "lim-1")

        let fixtureShapedTurn = firstLimitTurn + [activity("w1", turnID: "t1", inWork: true)]
        XCTAssertEqual(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [fixtureShapedTurn]), "lim-1")

        let backgroundTurn = [user("bg-1", turnID: "t2", sender: "backgroundTask"), header("t2", status: "completed")]
        let queuedTurn = [user("q-1", turnID: "t3", queued: true)]
        let sameTurnQueued = firstLimitTurn + [user("q-0", turnID: "t1", queued: true)]
        XCTAssertEqual(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [firstLimitTurn, backgroundTurn]), "lim-1")
        XCTAssertEqual(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [firstLimitTurn, queuedTurn]), "lim-1")
        XCTAssertEqual(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [firstLimitTurn, backgroundTurn, queuedTurn]), "lim-1")
        XCTAssertEqual(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [sameTurnQueued]), "lim-1")

        let secondLimitAfterSwitch = [user("u2", turnID: "t2"), header("t2", status: "failed", switchMark: mark),
                                      limit("lim-2", turnID: "t2")]
        XCTAssertEqual(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [firstLimitTurn, secondLimitAfterSwitch]), "lim-2")

        let inWorkLimitOnly = [user("u1", turnID: "t1"), header("t1", status: "completed"), limit("lim-w", turnID: "t1", inWork: true)]
        XCTAssertNil(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [inWorkLimitOnly]))

        let runningWithLimit = [user("u1", turnID: "t1"), header("t1", status: "running"), limit("lim-r", turnID: "t1")]
        XCTAssertNil(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [runningWithLimit]))

        var nonLimitError = RemoteItem(id: "err-2", turnId: "t2", kind: .error)
        nonLimitError.errorKind = "error"
        let clearingFollowUps: [(String, [RemoteItem])] = [
            ("running turn", [user("bg", turnID: "t2", sender: "backgroundTask"), header("t2", status: "running")]),
            ("handoff divider", [header("t2", status: "completed", switchMark: mark)]),
            ("assistant reply", [header("t2"), RemoteItem(id: "a2", turnId: "t2", kind: .assistant)]),
            ("tool activity", [header("t2"), activity("act-2", turnID: "t2", inWork: true)]),
            ("visible activity", [header("t2"), activity("act-3", turnID: "t2")]),
            ("plan", [header("t2"), RemoteItem(id: "p2", turnId: "t2", kind: .plan)]),
            ("notice", [header("t2"), RemoteItem(id: "n2", turnId: "t2", kind: .notice)]),
            ("approval", [header("t2"), RemoteItem(id: "ap2", turnId: "t2", kind: .approval)]),
            ("non-limit error", [header("t2"), nonLimitError]),
            ("human message", [user("u2", turnID: "t2"), header("t2")]),
            ("task message", [user("u2", turnID: "t2", sender: "task"), header("t2")]),
            ("yardlet notice user", [user("u2", turnID: "t2", sender: "yardletNotice"), header("t2")]),
            ("scheduled message", [user("u2", turnID: "t2", sender: "claudeSchedule"), header("t2")]),
        ]
        for (label, followUp) in clearingFollowUps {
            XCTAssertNil(MobileHarnessSwitchRules.latestUsageLimitItemID(in: [firstLimitTurn, followUp]), label)
        }
        XCTAssertNil(MobileHarnessSwitchRules.latestUsageLimitItemID(
            in: [firstLimitTurn + [RemoteItem(id: "ap-same", turnId: "t1", kind: .approval)]]))
        XCTAssertNil(MobileHarnessSwitchRules.latestUsageLimitItemID(
            in: [firstLimitTurn + [RemoteItem(id: "a-same", turnId: "t1", kind: .assistant)]]))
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
