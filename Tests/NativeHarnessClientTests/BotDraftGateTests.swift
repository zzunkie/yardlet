import Foundation
import XCTest
@testable import NativeHarnessClient

final class BotDraftGateTests: XCTestCase {
    private let clock = DraftTestClock()
    private let sender = FakeDraftSender()
    private let notices = DraftNotices()
    private let turns = BotTurnContexts()

    func testOneChangedCharacterAfterApprovalIsNeverSentAndTheDraftIsShownAgain() async throws {
        let tampers: [(String, (inout BotDraftContent) -> Void)] = [
            ("recipient", { $0.recipients[0] = "amy@example.con" }),
            ("subject", { $0.subject += "!" }),
            ("body", { $0.body = $0.body.replacingOccurrences(of: "3", with: "4") }),
            ("attachment", { $0.attachments[0].digest = "abd" })
        ]
        for (field, tamper) in tampers {
            let (store, gate) = try makeGate()
            let draft = try await gate.propose(Self.mail)
            let shown = draft.content.fingerprint
            let approval = try await gate.approve(draft.id, shownFingerprint: shown)
            XCTAssertEqual(approval, .countingDown(until: clock.now + BotLimits.sendUndoSeconds))
            try store.changeDraft(draft.id) { tamper(&$0.content) }
            clock.advance(BotLimits.sendUndoSeconds)
            await gate.dispatchDue()
            XCTAssertTrue(sender.sent.isEmpty, field)
            XCTAssertEqual(try store.draft(draft.id)?.status, .waiting, field)
            XCTAssertTrue(notices.all.contains { if case .changedSinceShown = $0 { true } else { false } }, field)

            let revised = try await gate.revise(draft.id, to: try XCTUnwrap(try store.draft(draft.id)).content)
            let stale = try await gate.approve(draft.id, shownFingerprint: shown)
            XCTAssertEqual(stale, .changedSinceShown(try XCTUnwrap(try store.draft(draft.id))), field)
            XCTAssertNotEqual(revised.content.fingerprint, shown, field)
            XCTAssertTrue(sender.sent.isEmpty, field)
        }
    }

    func testApprovalWaitsForTheUndoWindowAndSendsTheApprovedSnapshotOnce() async throws {
        let (store, gate) = try makeGate()
        let draft = try await gate.propose(Self.mail)
        XCTAssertEqual(draft.firstTimeRecipients, ["Amy <amy@example.com>", "bo@example.com"])
        XCTAssertEqual(draft.risk, BotDraftRisk(recipientCount: 2, firstTimeRecipients: draft.firstTimeRecipients,
                                                attachmentCount: 1, fromOutsideContent: false))

        _ = try await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint)
        clock.advance(BotLimits.sendUndoSeconds - 0.1)
        await gate.dispatchDue()
        XCTAssertTrue(sender.sent.isEmpty)
        let cancelled = try await gate.cancel(draft.id)
        XCTAssertTrue(cancelled)
        clock.advance(1)
        await gate.dispatchDue()
        XCTAssertTrue(sender.sent.isEmpty)
        XCTAssertEqual(try store.draft(draft.id)?.status, .waiting)

        _ = try await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint)
        clock.advance(BotLimits.sendUndoSeconds)
        await gate.dispatchDue()
        await gate.dispatchDue()
        let sent = try XCTUnwrap(try store.draft(draft.id))
        XCTAssertEqual(sender.sent, [FakeDraftSender.Call(content: Self.mail, sendID: sent.sendID)])
        XCTAssertEqual(sent.status, .sent)
        let activity = try store.activity(botID: "bot")
        XCTAssertEqual(activity.map(\.idempotencyKey), [sent.sendID])
        XCTAssertEqual(activity.first?.kind, "sent.mail")
        let cancelledAfterSending = try await gate.cancel(draft.id)
        XCTAssertFalse(cancelledAfterSending)
        let next = try await gate.propose(BotDraftContent(kind: .mail, channel: "Personal",
                                                          recipients: ["AMY@example.com", "cy@example.com"],
                                                          subject: "Again", body: "Hi"))
        XCTAssertEqual(next.firstTimeRecipients, ["cy@example.com"])
    }

    func testAnUnknownOutcomeIsNeverSentAgainUntilThePersonChecks() async throws {
        let (store, gate) = try makeGate()
        let outcomes = OutcomeBox()
        await gate.deliverOutcomes { outcomes.add($0) }
        let draft = try await gate.propose(Self.mail)
        sender.answer(.unknown("the connection dropped"))
        _ = try await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint)
        clock.advance(BotLimits.sendUndoSeconds)
        await gate.dispatchDue()
        clock.advance(60)
        await gate.dispatchDue()
        XCTAssertEqual(sender.sent.count, 1)
        XCTAssertEqual(try store.draft(draft.id)?.status, .uncertain)
        do {
            _ = try await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint)
            XCTFail("An uncertain send was approved again")
        } catch {
            XCTAssertEqual(error as? BotDraftRefusal, .needsCheck)
        }
        XCTAssertEqual(outcomes.all.map(\.kind), [.draftOutcome])
        XCTAssertTrue(outcomes.all[0].text.contains("Do not send it again"))
        XCTAssertTrue(try store.activity(botID: "bot").isEmpty)

        let firstSendID = sender.sent[0].sendID
        try await gate.resolveUncertain(draft.id, wentOut: false)
        _ = try await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint)
        clock.advance(BotLimits.sendUndoSeconds)
        await gate.dispatchDue()
        XCTAssertEqual(sender.sent.count, 2)
        XCTAssertNotEqual(sender.sent[1].sendID, firstSendID)
    }

    func testASendCutOffByQuittingBecomesUncertainAndACountdownGoesBackToWaiting() async throws {
        let (store, gate) = try makeGate()
        let sending = try await gate.propose(Self.mail)
        let counting = try await gate.propose(Self.mail)
        try store.changeDraft(sending.id) { $0.status = .sending }
        _ = try await gate.approve(counting.id, shownFingerprint: counting.content.fingerprint)

        let relaunched = BotDraftGate(botID: "bot", store: store, sender: sender, turns: turns, now: { [clock] in clock.now },
                                      sleep: { _ in }, notify: { [notices] in notices.add($0) })
        try await relaunched.recoverAfterLaunch()
        clock.advance(60)
        await relaunched.dispatchDue()
        XCTAssertTrue(sender.sent.isEmpty)
        XCTAssertEqual(try store.draft(sending.id)?.status, .uncertain)
        XCTAssertEqual(try store.draft(counting.id)?.status, .waiting)
        XCTAssertNil(try store.draft(counting.id)?.approvedFingerprint)
    }

    func testBotsCanNeverPayOrAnswerAnotherTasksRequestAndNeverSeeAlwaysAllow() {
        for name in ["payment", "Purchase", "approval", "transfer"] {
            XCTAssertThrowsError(try BotOutgoingRules.kind(named: name), name)
        }
        XCTAssertEqual(try BotOutgoingRules.kind(named: " Mail "), .mail)
        XCTAssertEqual(Set(BotDraftKind.allCases.map(\.rawValue)), ["mail", "invite", "message", "post"])

        let request = PermissionRequest(id: "1", title: "Send mail?", detail: nil, command: nil, actions: [
            PermissionRequestAction(id: "allow", label: "Allow", decision: .allow, kind: "allow"),
            PermissionRequestAction(id: "allow_session", label: "For session", decision: .allow, kind: "allow_session"),
            PermissionRequestAction(id: "allow_always", label: "Always", decision: .allow, kind: "allow_always"),
            PermissionRequestAction(id: "acceptForSession", label: "Accept", decision: .allow, kind: nil),
            PermissionRequestAction(id: "deny", label: "Deny", decision: .deny, kind: "deny")
        ])
        XCTAssertEqual(BotOutgoingRules.forBotSession(request).actions.map(\.id), ["allow", "deny"])
    }

    func testTheDraftCardReusesTheMailDetailAndNamesWhatNeedsCare() async throws {
        let (_, gate) = try makeGate()
        let draft = try await gate.propose(Self.mail)
        let card = BotDraftApprovalCard.request(draft, offerSendByWord: true)
        XCTAssertEqual(card.actions.map(\.id), [BotDraftApprovalCard.ActionID.send, BotDraftApprovalCard.ActionID.dontSend,
                                               BotDraftApprovalCard.ActionID.sendByWord])
        XCTAssertTrue(card.requiresInAppAnswer)
        let detail = try XCTUnwrap(card.detail)
        for line in [L10n.format("First time sending to: %@", "Amy <amy@example.com>, bo@example.com"),
                     L10n.format("Recipients: %lld", Int64(2)), L10n.format("Attachments to send: %lld", Int64(1)),
                     L10n.format("Subject: %@", "Plans"), "map.pdf", "Meet at 3"] {
            XCTAssertTrue(detail.contains(line), line)
        }
        var tainted = draft
        tainted.tainted = true
        let taintedCard = BotDraftApprovalCard.request(tainted, offerSendByWord: true)
        XCTAssertFalse(taintedCard.actions.contains { $0.id == BotDraftApprovalCard.ActionID.sendByWord })
        XCTAssertTrue(taintedCard.detail?.hasPrefix(L10n.string("Written after reading mail, the web or an event")) == true)
    }

    static let mail = BotDraftContent(kind: .mail, channel: "Personal", recipients: ["Amy <amy@example.com>", "bo@example.com"],
                                      subject: "Plans", body: "Meet at 3",
                                      attachments: [BotDraftAttachment(name: "map.pdf", size: 1_024, digest: "abc")])

    private func makeGate() throws -> (BotStateStore, BotDraftGate) {
        let store = try BotStateStore(url: nil, now: { [clock] in clock.now })
        try store.registerBot("bot", workspaceID: "home")
        turns.begin(.person("draft it"), botID: "bot", source: nil)
        let gate = BotDraftGate(botID: "bot", store: store, sender: sender, turns: turns, now: { [clock] in clock.now },
                                sleep: { _ in }, notify: { [notices] in notices.add($0) })
        return (store, gate)
    }
}

final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [BotWork] = []

    func add(_ work: BotWork) { lock.withLock { items.append(work) } }

    var all: [BotWork] { lock.withLock { items } }
}
