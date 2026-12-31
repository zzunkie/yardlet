import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

final class BotDraftGateTests: XCTestCase {
    private let clock = DraftTestClock()
    private let sender = FakeDraftSender()
    private let notices = DraftNotices()
    private let turns = BotTurnContexts()
    private let files = FakeDraftFiles()

    func testOneChangedCharacterAfterApprovalIsNeverSentAndTheDraftIsShownAgain() async throws {
        let tampers: [(String, (inout BotDraftContent) -> Void)] = [
            ("recipient", { $0.recipients[0] = "amy@example.con" }),
            ("cc", { $0.cc = ["cy@example.com"] }),
            ("bcc", { $0.bcc = ["dee@example.com"] }),
            ("subject", { $0.subject += "!" }),
            ("body", { $0.body = $0.body.replacingOccurrences(of: "3", with: "4") }),
            ("attachment record", { $0.attachments[0].digest = "abd" }),
            ("attachment file", { _ in self.files.put("/files/map.pdf", size: 1_024, digest: "abd") })
        ]
        for (field, tamper) in tampers {
            files.put("/files/map.pdf", size: 1_024, digest: "abc")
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

            var changed = try XCTUnwrap(try store.draft(draft.id)).content
            changed.subject += "?"
            let revised = try await gate.revise(draft.id, to: changed)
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
        XCTAssertEqual(draft.content.attachments, [BotDraftAttachment(location: "/files/map.pdf", name: "map.pdf",
                                                                      size: 1_024, digest: "abc")])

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
        XCTAssertEqual(sender.sent, [FakeDraftSender.Call(content: draft.content, sendID: sent.sendID)])
        XCTAssertEqual(sent.status, .sent)
        let activity = try store.activity(botID: "bot")
        XCTAssertEqual(activity.map(\.idempotencyKey), [sent.sendID])
        XCTAssertEqual(activity.first?.kind, "sent.mail")
        let cancelledAfterSending = try await gate.cancel(draft.id)
        XCTAssertFalse(cancelledAfterSending)
        let next = try await gate.propose(BotDraftContent(kind: .mail, channel: "Personal",
                                                          recipients: ["AMY@example.com, Cy <cy@example.com>"],
                                                          bcc: ["dee@example.com"], subject: "Again", body: "Hi"))
        XCTAssertEqual(next.content.recipients, ["AMY@example.com", "Cy <cy@example.com>"])
        XCTAssertEqual(next.firstTimeRecipients, ["Cy <cy@example.com>", "dee@example.com"])
        XCTAssertEqual(next.risk.recipientCount, 3)
        for bad in ["attacker@evil.com Amy <amy@example.com>", "nobody", "\"a@b\" <c@d.com>"] {
            do {
                _ = try await gate.propose(BotDraftContent(kind: .mail, channel: "Personal", recipients: [bad],
                                                           subject: "x", body: "x"))
                XCTFail("Accepted \(bad)")
            } catch {
                XCTAssertEqual(error as? BotDraftRefusal, .badAddress(bad))
            }
        }
        do {
            _ = try await gate.propose(BotDraftContent(kind: .mail, channel: "Personal", recipients: ["a@example.com"],
                                                       subject: "x", body: "x",
                                                       attachments: [BotDraftAttachment(location: "/files/missing.pdf")]))
            XCTFail("Accepted an attachment Yardlet cannot read")
        } catch {
            XCTAssertEqual(error as? BotDraftRefusal, .attachmentUnreadable("/files/missing.pdf"))
        }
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
        do {
            try await gate.discard(draft.id)
            XCTFail("An uncertain send was discarded")
        } catch {
            XCTAssertEqual(error as? BotDraftRefusal, .needsCheck)
        }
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

        let relaunched = BotDraftGate(botID: "bot", store: store, sender: sender, turns: turns, files: files,
                                      now: { [clock] in clock.now },
                                      sleep: { _ in }, channelAllowed: { _ in true }, notify: { [notices] in notices.add($0) })
        try await relaunched.recoverAfterLaunch()
        clock.advance(60)
        await relaunched.dispatchDue()
        XCTAssertTrue(sender.sent.isEmpty)
        XCTAssertEqual(try store.draft(sending.id)?.status, .uncertain)
        XCTAssertEqual(try store.draft(counting.id)?.status, .waiting)
        XCTAssertNil(try store.draft(counting.id)?.approvedFingerprint)
    }

    func testAnAttachmentChangedDuringTheUndoWindowIsShownAgainWithItsNewBytes() async throws {
        let (store, gate) = try makeGate()
        let draft = try await gate.propose(Self.mail)
        _ = try await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint)
        files.put("/files/map.pdf", size: 2_048, digest: "new")
        clock.advance(BotLimits.sendUndoSeconds)
        await gate.dispatchDue()
        let shown = try XCTUnwrap(try store.draft(draft.id))
        XCTAssertEqual(shown.status, .waiting)
        XCTAssertEqual(shown.content.attachments.first?.size, 2_048)
        XCTAssertEqual(shown.content.attachments.first?.digest, "new")
        XCTAssertTrue(BotDraftApprovalCard.detail(shown).contains("/files/map.pdf"))
        let stale = try await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint)
        guard case .changedSinceShown = stale else { return XCTFail("Approved the old bytes") }
        _ = try await gate.approve(draft.id, shownFingerprint: shown.content.fingerprint)
        clock.advance(BotLimits.sendUndoSeconds)
        await gate.dispatchDue()
        XCTAssertEqual(sender.sent.map(\.content.attachments.first?.digest), ["new"])

        let outcomes = OutcomeBox()
        await gate.deliverOutcomes { outcomes.add($0) }
        let next = try await gate.propose(Self.mail)
        _ = try await gate.approve(next.id, shownFingerprint: next.content.fingerprint)
        files.remove("/files/map.pdf")
        clock.advance(BotLimits.sendUndoSeconds)
        await gate.dispatchDue()
        await gate.dispatchDue()
        XCTAssertEqual(try store.draft(next.id)?.status, .failed)
        XCTAssertEqual(sender.sent.count, 1)
        XCTAssertEqual(outcomes.all.count, 1)
    }

    func testOnlyPlainVisibleFilesCanBeAttached() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bot-attach-\(UUID().uuidString)",
                                                                    directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = root.appending(path: ".ssh", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)
        try Data("key".utf8).write(to: secret.appending(path: "id_ed25519"))
        try Data("plan".utf8).write(to: root.appending(path: "plan.txt"))
        try FileManager.default.createSymbolicLink(at: root.appending(path: "export"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "plan-link.txt"),
                                                   withDestinationURL: root.appending(path: "plan.txt"))

        try FileManager.default.createDirectory(at: root.appending(path: "sub"), withIntermediateDirectories: true)
        let base = root.path(percentEncoded: false).hasSuffix("/") ? root.path(percentEncoded: false)
            : root.path(percentEncoded: false) + "/"
        XCTAssertNoThrow(try BotDraftLocalFiles.checked(base + "plan.txt"))
        for bad in [".ssh/id_ed25519", "export/id_ed25519", "plan-link.txt", "sub/../plan.txt", "export/../plan.txt",
                    "./plan.txt", "missing/../plan.txt"] {
            XCTAssertThrowsError(try BotDraftLocalFiles.checked(base + bad), bad)
        }
        XCTAssertThrowsError(try BotDraftLocalFiles.checked("plan.txt"))

        let windows = PathRules.windows
        XCTAssertEqual(BotDraftLocalFiles.ancestry(#"\\server\share\export\keys.txt"#, rules: windows)?.count, 2)
        XCTAssertEqual(BotDraftLocalFiles.ancestry(#"\\server\share\link.txt"#, rules: windows)?.count, 1)
        XCTAssertEqual(BotDraftLocalFiles.ancestry(#"\\?\C:\export\keys.txt"#, rules: windows)?.count, 2)
        XCTAssertEqual(BotDraftLocalFiles.ancestry(#"C:\work\export\keys.txt"#, rules: windows)?.count, 3)
        for bad in [#"C:\work\export.\keys.txt"#, #"C:\work\export \keys.txt"#, #"C:\work\file.txt:ads"#,
                    #"C:\work\NUL\keys.txt"#, #"C:\work\..\keys.txt"#, #"work\keys.txt"#] {
            XCTAssertNil(BotDraftLocalFiles.ancestry(bad, rules: windows), bad)
        }
        XCTAssertEqual(BotDraftLocalFiles.ancestry("/var/folders/plan.txt", rules: .posix),
                       ["/var", "/var/folders", "/var/folders/plan.txt"])
    }

    func testSendByWordIsNeverTurnedOnFromADraftThatCannotBeSent() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bot-word-\(UUID().uuidString)",
                                                                    directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, gate) = try makeGate()
        try store.registerBot("other", workspaceID: "home")
        let definitions = BotDefinitionStore(dataRoot: root, state: store)
        guard case let .success(document) = BotDefinitionDocument.parse("version: 1\nname: Day\n") else { return XCTFail() }
        try store.deleteBot("bot", includingSharedMemories: true)
        try definitions.create(document, instructions: "Help.", workspaceID: "home", botID: "bot")
        func sendByWord() throws -> Bool { try XCTUnwrap(try definitions.active(botID: "bot")).definition.sendByWord }

        let stale = try await gate.propose(Self.mail)
        var changed = stale.content
        changed.subject = "Other"
        _ = try await gate.revise(stale.id, to: changed)
        let answer = try await gate.answer(.sendByWord, draftID: stale.id, shownFingerprint: stale.content.fingerprint,
                                           definitions: definitions)
        guard case .changedSinceShown = answer else { return XCTFail("Approved a stale draft") }
        XCTAssertFalse(try sendByWord())

        var cases: [(String, BotDraftRefusal)] = []
        let tainted = try await gate.propose(Self.mail)
        try store.changeDraft(tainted.id) { $0.tainted = true }
        cases.append((tainted.id, .fromOutsideContent))
        let uncertain = try await gate.propose(Self.mail)
        try store.changeDraft(uncertain.id) { $0.status = .uncertain }
        cases.append((uncertain.id, .needsCheck))
        let foreign = BotDraftGate(botID: "other", store: store, sender: sender, turns: turns, files: files,
                                   now: { [clock] in clock.now }, channelAllowed: { _ in true })
        let theirs = try await foreign.propose(Self.mail)
        cases.append((theirs.id, .notFound(theirs.id)))
        let declined = try await gate.propose(Self.mail)
        try await gate.discard(declined.id)
        cases.append((declined.id, .notOpen(.discarded)))
        for (id, refusal) in cases {
            let shown = try XCTUnwrap(try store.draft(id)).content.fingerprint
            do {
                _ = try await gate.answer(.sendByWord, draftID: id, shownFingerprint: shown, definitions: definitions)
                XCTFail("Answered \(refusal)")
            } catch {
                XCTAssertEqual(error as? BotDraftRefusal, refusal)
            }
            XCTAssertFalse(try sendByWord(), "\(refusal)")
        }
        let cutOff = BotDraftGate(botID: "bot", store: store, sender: sender, turns: turns, files: files,
                                  now: { [clock] in clock.now }, channelAllowed: { _ in false })
        let lost = try await cutOff.propose(Self.mail)
        do {
            _ = try await cutOff.answer(.sendByWord, draftID: lost.id, shownFingerprint: lost.content.fingerprint,
                                        definitions: definitions)
            XCTFail("Answered a draft whose account the bot lost")
        } catch {
            XCTAssertEqual(error as? BotDraftRefusal, .channelUnavailable)
        }
        XCTAssertFalse(try sendByWord())

        let good = try await gate.propose(Self.mail)
        let approved = try await gate.answer(.sendByWord, draftID: good.id, shownFingerprint: good.content.fingerprint,
                                             definitions: definitions)
        XCTAssertEqual(approved, .countingDown(until: clock.now + BotLimits.sendUndoSeconds))
        XCTAssertTrue(try sendByWord())
    }

    func testDiscardingTellsTheBotAndCannotReachAnotherBotsDraft() async throws {
        let (store, gate) = try makeGate()
        try store.registerBot("other", workspaceID: "home")
        let outcomes = OutcomeBox()
        await gate.deliverOutcomes { outcomes.add($0) }
        let draft = try await gate.propose(Self.mail)
        let foreign = BotDraftGate(botID: "other", store: store, sender: sender, turns: turns, files: files,
                                   now: { [clock] in clock.now }, channelAllowed: { _ in true })
        do {
            try await foreign.discard(draft.id)
            XCTFail("Another bot discarded this draft")
        } catch {
            XCTAssertEqual(error as? BotDraftRefusal, .notFound(draft.id))
        }
        let answer = try await gate.answer(.dontSend, draftID: draft.id, shownFingerprint: draft.content.fingerprint,
                                           definitions: nil)
        XCTAssertEqual(answer, .discarded)
        XCTAssertEqual(try store.draft(draft.id)?.status, .discarded)
        XCTAssertEqual(outcomes.all.map(\.text), [BotDraftOutcomeText.text(try XCTUnwrap(try store.draft(draft.id)))])
        XCTAssertTrue(outcomes.all[0].text.contains("declined"))
        XCTAssertTrue(notices.all.contains { if case .outcome = $0 { true } else { false } })
        XCTAssertTrue(BotDraftOutcomeText.proposed(draft).contains("Nothing was sent"))
        do {
            try await gate.discard(draft.id)
            XCTFail("Discarded twice")
        } catch {
            XCTAssertEqual(error as? BotDraftRefusal, .notOpen(.discarded))
        }
        XCTAssertEqual(outcomes.all.count, 1)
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
            PermissionRequestAction(id: "approvedPolicyAmendment", label: "Policy", decision: .allow, kind: nil),
            PermissionRequestAction(id: "trust_workspace", label: "Trust", decision: .allow, kind: nil),
            PermissionRequestAction(id: "deny", label: "Deny", decision: .deny, kind: "deny")
        ])
        XCTAssertEqual(BotOutgoingRules.forBotSession(request).actions.map(\.id), ["allow", "deny"])
        XCTAssertEqual(BotOutgoingRules.choice(for: request, decision: .allow), .allowOnly("allow"))
        XCTAssertEqual(BotOutgoingRules.choice(for: request, decision: .deny), .deny)
        let onlyStanding = PermissionRequest(id: "2", title: "Run?", detail: nil, command: nil, actions: [
            PermissionRequestAction(id: "allow_always", label: "Always", decision: .allow, kind: "allow_always"),
            PermissionRequestAction(id: "deny", label: "Deny", decision: .deny, kind: "deny")
        ])
        XCTAssertEqual(BotOutgoingRules.choice(for: onlyStanding, decision: .allow), .deny)
        XCTAssertEqual(BotOutgoingRules.choice(for: PermissionRequest(id: "3", title: "Run?", detail: nil, command: nil),
                                               decision: .allow), .allow)
    }

    func testTheDraftCardReusesTheMailDetailAndNamesWhatNeedsCare() async throws {
        let (_, gate) = try makeGate()
        var long = Self.mail
        long.body = "Meet at 3\n" + String(repeating: "long ", count: 400) + "end"
        let draft = try await gate.propose(long)
        let card = BotDraftApprovalCard.request(draft, offerSendByWord: true)
        XCTAssertEqual(card.actions.map(\.id), [BotDraftCardAction.send, .dontSend, .sendByWord].map(\.rawValue))
        XCTAssertTrue(card.requiresInAppAnswer)
        let detail = try XCTUnwrap(card.detail)
        for line in [L10n.format("First time sending to: %@", "Amy <amy@example.com>, bo@example.com"),
                     L10n.format("Recipients: %lld", Int64(2)), L10n.format("Attachments to send: %lld", Int64(1)),
                     L10n.format("Subject: %@", "Plans"), L10n.format("Account: %@", "Personal"), "map.pdf",
                     String(repeating: "long ", count: 400) + "end"] {
            XCTAssertTrue(detail.contains(line), line)
        }
        XCTAssertFalse(detail.contains("…"))
        var tainted = draft
        tainted.tainted = true
        let taintedCard = BotDraftApprovalCard.request(tainted, offerSendByWord: true)
        XCTAssertFalse(taintedCard.actions.contains { $0.id == BotDraftCardAction.sendByWord.rawValue })
        XCTAssertTrue(taintedCard.detail?.hasPrefix(L10n.string("Written after reading mail, the web or an event")) == true)
    }

    static let mail = BotDraftContent(kind: .mail, channel: "Personal", recipients: ["Amy <amy@example.com>", "bo@example.com"],
                                      subject: "Plans", body: "Meet at 3",
                                      attachments: [BotDraftAttachment(location: "/files/map.pdf")])

    private func makeGate() throws -> (BotStateStore, BotDraftGate) {
        let store = try BotStateStore(url: nil, now: { [clock] in clock.now })
        try store.registerBot("bot", workspaceID: "home")
        turns.begin(.person("draft it"), botID: "bot", source: nil)
        let gate = BotDraftGate(botID: "bot", store: store, sender: sender, turns: turns, files: files,
                                now: { [clock] in clock.now }, sleep: { _ in try? await Task.sleep(for: .seconds(3_600)) },
                                channelAllowed: { _ in true }, notify: { [notices] in notices.add($0) })
        return (store, gate)
    }
}

final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [BotWork] = []

    func add(_ work: BotWork) { lock.withLock { items.append(work) } }

    var all: [BotWork] { lock.withLock { items } }
}
