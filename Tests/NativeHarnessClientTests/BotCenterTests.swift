import AppKit
import SwiftUI
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class BotCenterTests: XCTestCase {
    private final class CountingFiller: BotSketchFilling, @unchecked Sendable {
        var calls: [String] = []
        func fill(_ sentence: String, agent: String, into sketch: BotSketch, offered: [BotAccessItem]) async throws -> BotSketch {
            calls.append(sentence)
            var filled = sketch
            filled.name = "Filled"
            filled.access = Set(offered.filter { $0.kind == .calendar })
            return filled
        }
    }

    private struct Fixture {
        let center: BotCenter
        let runner: FakeBotRunner
        let filler: CountingFiller
        let defaults: UserDefaults
        let online: Box
    }

    private final class Box { var value = true }

    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    private func fixture(defaults: UserDefaults? = nil, root: URL? = nil, state: BotStateStore? = nil) throws -> Fixture {
        let root = root ?? FileManager.default.temporaryDirectory.appending(path: "bot-center-" + UUID().uuidString)
        folders.append(root)
        let state = try state ?? BotStateStore(url: nil)
        let runner = FakeBotRunner(["capable": FakeBotRunner.profile(vendor: "one"),
                                    "open": FakeBotRunner.profile(vendor: "two", connectors: false, block: false)])
        let filler = CountingFiller()
        let suite = defaults ?? UserDefaults(suiteName: "bot-center-" + UUID().uuidString)!
        let online = Box()
        let services = BotCenter.Services(
            state: state, definitions: BotDefinitionStore(dataRoot: root, state: state),
            archive: SQLiteConversationArchiveStore(inMemory: true), runner: runner,
            workingRoot: root.appending(path: "work"), outboxURL: root.appending(path: "outbox.json"), device: "This Mac",
            filler: filler,
            agents: { [BotAgentChoice(id: "capable", name: "Capable"), BotAgentChoice(id: "open", name: "Open")] },
            mailAccounts: { ["me@example.com"] },
            deviceOnline: { _ in online.value })
        return Fixture(center: BotCenter(services: services, defaults: suite), runner: runner, filler: filler,
                       defaults: suite, online: online)
    }

    private func makeBot(_ center: BotCenter, template: BotTemplate = .day) throws -> String {
        center.useTemplate(template)
        return try XCTUnwrap(center.create())
    }

    func testStartingFromAnExampleOrBlankAsksNoAIAndOnlyASentenceDoes() async throws {
        let fixture = try fixture()
        let center = fixture.center
        center.useTemplate(.day)
        XCTAssertEqual(center.screen, .review)
        XCTAssertEqual(center.sketch?.agent, "capable")
        XCTAssertTrue(center.sketch?.access.contains(BotAccessItem(kind: .mail, name: "me@example.com")) == true)
        center.fillInDirectly()
        XCTAssertEqual(center.sketch?.origin, .blank)
        XCTAssertTrue(fixture.filler.calls.isEmpty)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
        XCTAssertEqual(try fixture.center.services.state.botIDs(), [])

        center.start()
        center.fill(from: "Check my calendar every morning")
        try await waitUntil { center.screen == .review }
        XCTAssertEqual(fixture.filler.calls, ["Check my calendar every morning"])
        XCTAssertEqual(center.sketch?.access, [BotAccessItem(kind: .calendar)])
        XCTAssertEqual(try center.services.state.botIDs(), [])
    }

    func testReviewDimsAnAgentThatCannotFenceABotReadingMail() throws {
        let center = try fixture().center
        let mail = BotAccessItem.access([BotAccessItem(kind: .mail)])
        XCTAssertEqual(center.reasons(for: "open", access: mail), [.connectorsStayOn, .shellAndWebStayOpen])
        XCTAssertEqual(center.reasons(for: "capable", access: mail), [])
        XCTAssertEqual(center.reasons(for: "open", access: [:]), [])
        XCTAssertFalse(BotText.reason(.connectorsStayOn).isEmpty)
    }

    func testCreateOpensTheChatAndListsTheBot() throws {
        let center = try fixture().center
        let id = try makeBot(center)
        XCTAssertEqual(center.screen, .chat(id))
        XCTAssertEqual(center.bots.map(\.id), [id])
        XCTAssertNotNil(try center.services.state.workingFolder(botID: id))
        XCTAssertNil(center.sketch)
    }

    func testMailDraftCardMovesFromFirstToAgainToLeaving() throws {
        let center = try fixture().center
        let id = try makeBot(center)
        let now = Date()
        var draft = BotDraft(id: "d1", botID: id, content: BotDraftContent(kind: .mail, channel: "me@example.com",
                                                                         recipients: ["new@example.com"], subject: "Hi",
                                                                         body: "Thursday works."),
                             createdAt: now, updatedAt: now, shownAt: now, sendID: "s1", tainted: false)
        draft.firstTimeRecipients = ["new@example.com"]
        center.received(.shown(draft, offerSendByWord: false), botID: id)
        XCTAssertEqual(center.drafts[id]?.map(\.stage), [.first])
        center.received(.shown(draft, offerSendByWord: true), botID: id)
        XCTAssertEqual(center.drafts[id]?.map(\.stage), [.again])
        XCTAssertTrue(center.drafts[id]?.first?.mayOfferSendByWord == true)
        let until = now.addingTimeInterval(BotLimits.sendUndoSeconds)
        center.received(.countingDown(draft, until: until), botID: id)
        XCTAssertEqual(center.drafts[id]?.map(\.stage), [.leaving(until: until)])
        XCTAssertEqual(BotText.countdown(until: until, now: now), L10n.format("Sending in %llds", Int64(5)))
        center.received(.outcome(draft), botID: id)
        XCTAssertEqual(center.drafts[id], [])
    }

    func testRuleChangeCanApplyOnlyTheNarrowPart() throws {
        let center = try fixture().center
        let id = try makeBot(center, template: .talk)
        let active = try XCTUnwrap(center.services.definitions.active(botID: id))
        let edits = BotRuleEdits(schedules: [BotTrigger(name: "Morning", when: "weekdays 09:00", task: "Check", isEnabled: true)],
                                 access: BotAccessItem.access([BotAccessItem(kind: .calendar)]))
        let proposal = try XCTUnwrap(BotRuleProposal.make(botID: id, active: active.document, instructions: active.instructions,
                                                          edits: edits))
        XCTAssertTrue(proposal.widensAccess)
        XCTAssertTrue(center.proposed(proposal))
        XCTAssertEqual(center.rules[id], proposal)
        XCTAssertTrue(center.approve(proposal, keeping: .access))
        let after = try XCTUnwrap(center.services.definitions.active(botID: id)).definition
        XCTAssertEqual(after.schedules.map(\.when), ["weekdays 09:00"])
        XCTAssertEqual(after.access, active.definition.access)
        XCTAssertNil(center.rules[id])
    }

    func testABotProposesRuleChangesOnlyInThePersonsTurnAndChangesNothingItself() async throws {
        let center = try fixture().center
        let id = try makeBot(center, template: .talk)
        let before = try XCTUnwrap(center.services.definitions.active(botID: id)).revision.id
        let turns = BotTurnContexts()
        let service = BotToolService(store: center.services.state, turns: turns,
                                     rulesProposed: { proposal in await center.proposed(proposal) })
        let arguments = ToolJSON.object(["action": .string("change_rules"), "see": .array([.string("calendar")]),
                                         "schedules": .array([.object(["name": .string("Morning"),
                                                                       "when": .string("weekdays 09:00")])])])
        turns.begin(BotWork(kind: .schedule, text: "Look"), botID: id, source: nil)
        let unattended = await service.callBotTool(named: BotToolCatalog.promise, arguments: arguments, botID: id)
        _ = turns.end(botID: id)
        XCTAssertTrue(unattended.isError)
        XCTAssertNil(center.rules[id])

        turns.begin(.person("Look at my calendar every weekday morning"), botID: id, source: nil)
        let asked = await service.callBotTool(named: BotToolCatalog.promise, arguments: arguments, botID: id)
        _ = turns.end(botID: id)
        XCTAssertFalse(asked.isError, asked.text)
        let proposal = try XCTUnwrap(center.rules[id])
        XCTAssertEqual(Set(proposal.parts), [.schedules, .access])
        XCTAssertEqual(try center.services.definitions.active(botID: id)?.revision.id, before)
    }

    func testAboutListsWhatItKnowsAndJumpsToTheTurnItCameFrom() throws {
        let center = try fixture().center
        let id = try makeBot(center)
        let source = BotSourceRef(taskID: BotCenter.conversationID(id).uuidString, position: 4)
        _ = try center.services.state.remember("Prefers afternoon meetings", scope: .currentState, botID: id,
                                               provenance: .person, source: source)
        let moment = Date().addingTimeInterval(86_400)
        _ = try center.services.state.addPromise(botID: id, title: "Check the reply", task: "Check the reply",
                                                 whenSpec: ScheduleToolText.iso(moment, calendar: .current),
                                                 source: source, trigger: .once(moment))
        _ = try center.services.state.recordActivity(botID: id, kind: "session.opened", summary: "firstSession")
        let about = try XCTUnwrap(center.about(id))
        XCTAssertEqual(about.memories.map(\.text), ["Prefers afternoon meetings"])
        XCTAssertEqual(about.promises.map { BotText.when($0) }, [ScheduleText.summary(.once(moment), now: Date())])
        XCTAssertEqual(about.activity, [])
        XCTAssertFalse(about.access.isEmpty)
        center.aboutBotID = id
        center.close()
        center.jump(to: source)
        XCTAssertEqual(center.screen, .chat(id))
        XCTAssertEqual(center.focus, source)
        XCTAssertNil(center.aboutBotID)
    }

    func testBotScreensSayNothingAboutDefinitionsStateSessionsOrCompaction() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folders = ["Sources/NativeHarnessClient/Views/Bots", "Sources/NativeHarnessClient/Presentation/Bots"]
        let pattern = try NSRegularExpression(pattern: #"L10n\.(?:string|format)\(\s*"((?:[^"\\]|\\.)*)""#)
        var found: [String] = []
        for folder in folders {
            for name in try FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)
            where name.hasSuffix(".swift") {
                let text = try String(contentsOf: root.appending(path: folder + "/" + name), encoding: .utf8)
                for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    let key = (text as NSString).substring(with: match.range(at: 1))
                    for word in ["definition", "state", "session", "compact"] where key.lowercased().contains(word) {
                        found.append(name + ": " + key)
                    }
                }
            }
        }
        XCTAssertEqual(found, [])
    }

    func testSidebarSectionHidesWithNoBotsAndNoAgentsAndHoldsBothOtherwise() throws {
        let center = try fixture().center
        let agents = PersonalAgentCenter()
        func height() -> CGFloat {
            let view = NSHostingView(rootView: BotSidebarSection(center: center, agents: agents, shownAgent: nil,
                                                                 openAgent: { _ in }, openBot: { _ in }, add: {})
                .frame(width: 244))
            return view.fittingSize.height
        }
        XCTAssertEqual(height(), 0)
        agents.useFixture(agents: [PersonalAgent(id: PersonalAgentIdentity(accountID: "a", userID: "u", agentID: "dots",
                                                                           roomID: "r"),
                                                 name: "Dots", rootThreadID: nil, isPaused: false, isPrimary: true)],
                          messages: [])
        let withAgent = height()
        XCTAssertGreaterThan(withAgent, 0)
        _ = try makeBot(center)
        XCTAssertGreaterThan(height(), withAgent)
    }

    func testHomeRecipientStartsAsNewTaskAndStaysWhereThePersonLeftIt() throws {
        let first = try fixture()
        XCTAssertEqual(first.center.recipient, .newTask)
        let id = try makeBot(first.center)
        first.center.recipient = .bot(id)
        let again = try fixture(defaults: first.defaults, root: first.center.services.definitions.root.deletingLastPathComponent(),
                                state: first.center.services.state)
        XCTAssertEqual(again.center.recipient, .bot(id))
        let stranger = try fixture(defaults: first.defaults)
        XCTAssertEqual(stranger.center.recipient, .newTask)
    }

    func testMessagesToAnOfflineDeviceWaitAsNotSentAndGoOutOnReconnect() async throws {
        let fixture = try fixture()
        let center = fixture.center
        let id = try makeBot(center, template: .talk)
        fixture.online.value = false
        center.reloadBots()
        center.send("Are you there?", to: id)
        XCTAssertEqual(center.notSent(id).map(\.text), ["Are you there?"])
        try await waitUntil { center.rows[id]?.contains { if case .notSent = $0.kind { true } else { false } } == true }
        XCTAssertTrue(fixture.runner.sent.isEmpty)

        fixture.online.value = true
        center.devicesChanged()
        XCTAssertEqual(center.notSent(id), [])
        try await waitUntil { fixture.runner.sent.contains { $0.text.contains("Are you there?") } }
        try await waitUntil { center.rows[id]?.contains { $0.kind == .bot("ok") } == true }
    }
}
