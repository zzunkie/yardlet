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

    private struct FaceImaging: BotFaceImaging {
        func fitted(_ data: Data, longestSide: Int) -> Data? { data }
        func cropped(_ data: Data, to crop: BotFaceCrop, side: Int) -> Data? { data }
    }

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
            filler: filler, imaging: FaceImaging(),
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

    func testAShownBotTabTakesNoUnreadMarkAndEachWindowKeepsItsOwnScreens() throws {
        let center = try fixture().center
        let id = try makeBot(center)
        center.close()
        var shown: Set<String> = []
        center.isShowing = { shown.contains($0) }
        center.noteReply(id)
        XCTAssertEqual(center.replies[id], 1)
        center.markRead(id)
        XCTAssertNil(center.replies[id], "opening the tab again clears the mark")
        shown = [id]
        center.noteReply(id)
        XCTAssertNil(center.replies[id], "a reply to the bot a tab shows is already read")

        var forgotten: [String] = []
        center.onForget = { forgotten.append($0) }
        let one = UUID(), two = UUID()
        center.activeWindow = two
        center.start()
        XCTAssertTrue(center.showsScreen(in: two))
        XCTAssertFalse(center.showsScreen(in: one), "a new bot started in one window stays there")
        center.close(in: one)
        XCTAssertNotNil(center.screen, "another window leaves it open")
        center.activeWindow = one
        center.aboutBotID = id
        XCTAssertTrue(center.showsAbout(id, in: one))
        XCTAssertFalse(center.showsAbout(id, in: two))
        center.close(in: two)
        XCTAssertNil(center.screen)
        XCTAssertEqual(center.aboutBotID, id)
        center.forget(id)
        XCTAssertEqual(forgotten, [id], "deleting a bot closes its tabs")
    }

    func testABotDescribedInOneWindowIsReviewedThereAfterTheOtherWindowComesForward() async throws {
        let center = try fixture().center
        let one = UUID(), two = UUID()
        center.activeWindow = two
        center.start()
        center.fill(from: "Check my calendar every morning")
        center.activeWindow = one
        try await waitUntil { center.screen == .review }
        XCTAssertTrue(center.showsScreen(in: two))
        XCTAssertFalse(center.showsScreen(in: one), "the review stays in the window that asked for it")
    }

    func testAWindowConnectsToTheBotsWhenTheyArriveAfterIt() async throws {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        let center = try fixture().center
        let id = try makeBot(center)
        center.close()
        center.noteReply(id)
        XCTAssertEqual(center.replies[id], 1)
        let windows = SplitWindows(repository: InMemorySplitRepository())
        windows.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        windows.front.activate(.bot(id))
        let late = LateBots()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("LateBots")))
        let host = WindowlessRender.Host(AnyView(LateBotsWindow(late: late, windows: windows, mailbox: MailboxCenter(defaults: defaults),
                                                                notes: NoteBook(defaults: defaults))),
                                         size: NSSize(width: 320, height: 240))
        defer { host.close() }
        host.settle(passes: 4)
        late.center = center
        await host.settle(until: { center.replies[id] == nil })
        XCTAssertTrue(center.isShowing(id), "a reply to the bot the restored tab shows is read")
        center.forget(id)
        XCTAssertEqual(windows.front.tabs, [], "deleting the bot closes its tab")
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

    func testChangingOnlyTheSafePartsLeavesEveryWideningOut() throws {
        let center = try fixture().center
        let id = try makeBot(center, template: .talk)
        let active = try XCTUnwrap(center.services.definitions.active(botID: id))
        let edits = BotRuleEdits(job: "Answer in short sentences",
                                 schedules: [.proposed(name: "Morning", when: "weekdays 09:00", task: "Check", replacing: [])],
                                 access: BotAccessItem.access([BotAccessItem(kind: .calendar)]))
        let proposal = try XCTUnwrap(BotRuleProposal.make(botID: id, active: active.document, instructions: active.instructions,
                                                          edits: edits))
        XCTAssertEqual(Set(proposal.parts), [.job, .schedules, .access])
        XCTAssertTrue(proposal.widens(.schedules) && proposal.widens(.access))
        XCTAssertEqual(proposal.safeParts, [.job])
        XCTAssertTrue(center.proposed(proposal))
        XCTAssertTrue(center.approve(proposal, onlySafeParts: true))
        let after = try XCTUnwrap(center.services.definitions.active(botID: id))
        XCTAssertEqual(after.instructions, "Answer in short sentences")
        XCTAssertEqual(after.definition.schedules, active.definition.schedules)
        XCTAssertEqual(after.definition.access, active.definition.access)
        XCTAssertNil(center.rules[id])

        var edited = after.document
        edited.update { definition in
            definition.name = "Sage"
            definition.sendByWord = true
            definition.agent = "open"
        }
        edited.root.set("reach", .string("everywhere"))
        let file = try center.services.definitions.folder(for: id).appending(path: BotDefinitionFiles.definition)
        try edited.text.write(to: file, atomically: true, encoding: .utf8)
        center.refreshRules(id)
        let pending = try XCTUnwrap(center.rules[id])
        XCTAssertTrue(pending.fromFile)
        XCTAssertEqual(Set(pending.parts), [.name, .agent, .sendByWord, .other])
        XCTAssertTrue([.agent, .sendByWord, .other].allSatisfy(pending.widens))
        XCTAssertEqual(pending.safeParts, [.name])
        XCTAssertTrue(center.approve(pending, onlySafeParts: true))
        let narrowed = try XCTUnwrap(center.services.definitions.active(botID: id))
        XCTAssertEqual(narrowed.definition.name, "Sage")
        XCTAssertFalse(narrowed.definition.sendByWord)
        XCTAssertEqual(narrowed.definition.agent, after.definition.agent)
        XCTAssertNil(narrowed.document.root["reach"])
        XCTAssertNil(try center.services.definitions.refresh(botID: id).pending)
    }

    func testSchedulesThePersonTurnsOnOrApprovesRunOnTheirOwn() throws {
        let center = try fixture().center
        for template in [BotTemplate.watch, .day] {
            XCTAssertEqual(template.sketch(agent: "capable", device: "This Mac", mailAccounts: []).schedule?.isOn, false)
        }
        let capabilities = FakeBotRunner.profile(vendor: "one").capabilities
        center.useTemplate(.day)
        center.sketch?.schedule?.isOn = true
        let id = try XCTUnwrap(center.create())
        let active = try XCTUnwrap(center.services.definitions.active(botID: id))
        XCTAssertEqual(active.definition.schedules.map { BotUnattended.runs($0, on: capabilities) }, [true])

        let evening = BotTrigger.proposed(name: "Evening", when: "daily 18:00", task: "Wrap up",
                                          replacing: active.definition.schedules)
        let proposal = try XCTUnwrap(BotRuleProposal.make(
            botID: id, active: active.document, instructions: active.instructions,
            edits: BotRuleEdits(schedules: active.definition.schedules + [evening])))
        XCTAssertTrue(center.approve(proposal))
        let approved = try XCTUnwrap(center.services.definitions.active(botID: id)).definition.schedules
        XCTAssertEqual(approved.map { BotUnattended.runs($0, on: capabilities) }, [true, true])
    }

    func testAPictureChosenWhileReviewingShowsThereAndBecomesTheBotsFace() throws {
        let center = try fixture().center
        center.useTemplate(.talk)
        center.pickSketchFace(.image(Data("picture".utf8), crop: .face))
        guard case let .image(files)? = center.sketch?.face else { return XCTFail("The review shows the creature") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.full.nativePath))
        let id = try XCTUnwrap(center.create())
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.full.nativePath))
        guard case .image? = center.bot(id)?.face else { return XCTFail("The bot lost the picture") }

        center.useTemplate(.talk)
        center.pickSketchFace(.image(Data("picture".utf8), crop: .face))
        center.pickSketchFace(.creature(.standard))
        XCTAssertEqual(center.sketch?.face, .creature(.standard))
        XCTAssertNil(center.sketch?.picture)
    }

    func testConfirmAndEscapeGoToTheCardOnTopAndAnsweringTwiceIsIgnored() throws {
        let center = try fixture().center
        let id = try makeBot(center)
        let now = Date()
        let draft = BotDraft(id: "d1", botID: id, content: BotDraftContent(kind: .mail, channel: "me@example.com",
                                                                         recipients: ["new@example.com"], subject: "Hi",
                                                                         body: "Thursday works."),
                             createdAt: now, updatedAt: now, shownAt: now, sendID: "s1", tainted: false)
        center.received(.shown(draft, offerSendByWord: true), botID: id)
        XCTAssertEqual(center.confirmTarget(id), .draft("d1"))
        XCTAssertNil(center.escapeTarget(id))
        let card = try XCTUnwrap(center.drafts[id]?.first)
        center.allowWord(true, on: card)
        XCTAssertEqual(center.drafts[id]?.first?.allowsWord, true)

        let active = try XCTUnwrap(center.services.definitions.active(botID: id))
        let proposal = try XCTUnwrap(BotRuleProposal.make(botID: id, active: active.document, instructions: active.instructions,
                                                          edits: BotRuleEdits(job: "Only weekdays")))
        XCTAssertTrue(center.proposed(proposal))
        XCTAssertEqual(center.confirmTarget(id), .rule)
        XCTAssertEqual(center.confirmTarget(id, composing: " \n"), .rule)
        XCTAssertNil(center.confirmTarget(id, composing: "Change the draft “Hi”: later"))
        XCTAssertEqual(center.escapeTarget(id), .rule)
        center.approve(proposal)
        XCTAssertNil(center.rules[id])
        XCTAssertEqual(try center.services.definitions.active(botID: id)?.instructions, "Only weekdays")
        XCTAssertEqual(center.confirmTarget(id), .draft("d1"))

        center.send(card)
        XCTAssertEqual(center.drafts[id]?.first?.isAnswering, true)
        XCTAssertNil(center.confirmTarget(id))
        center.received(.countingDown(draft, until: now.addingTimeInterval(BotLimits.sendUndoSeconds)), botID: id)
        XCTAssertEqual(center.escapeTarget(id), .draft("d1"))
        XCTAssertNil(center.confirmTarget(id))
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

    func testHomeSendsNothingToABotOrAgentWhileTheDraftHoldsFiles() throws {
        let fixture = try fixture()
        let center = fixture.center
        let id = try makeBot(center, template: .talk)
        center.close()
        var toAgent: [String] = []
        let recipients = HomeRecipients(center: center, agents: [HomeRecipientAgent(id: "juniper", name: "Juniper",
                                                                                    avatar: nil, isOnline: true)],
                                        sendToAgent: { _, text in toAgent.append(text) }, reconnect: {})
        for recipient in [BotHomeRecipient.bot(id), .personalAgent("juniper")] {
            center.recipient = recipient
            XCTAssertFalse(recipients.canDeliver("Here is the file", carriesFiles: true))
            XCTAssertFalse(recipients.deliver("Here is the file", carriesFiles: true))
        }
        XCTAssertNil(center.screen)
        XCTAssertTrue(toAgent.isEmpty)
        XCTAssertTrue(fixture.runner.sent.isEmpty)

        XCTAssertTrue(recipients.deliver("Hello", carriesFiles: false))
        XCTAssertEqual(toAgent, ["Hello"])
    }

    func testMessagesToAnOfflineDeviceWaitAsNotSentAndGoOutOnlyOnceDelivered() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bot-center-" + UUID().uuidString)
        let state = try BotStateStore(url: nil)
        let fixture = try fixture(root: root, state: state)
        let center = fixture.center
        let id = try makeBot(center, template: .talk)
        fixture.online.value = false
        center.reloadBots()
        center.send("Are you there?", to: id)
        XCTAssertEqual(center.notSent(id).map(\.text), ["Are you there?"])
        try await waitUntil { center.rows[id]?.contains { if case .notSent = $0.kind { true } else { false } } == true }
        XCTAssertTrue(fixture.runner.sent.isEmpty)

        fixture.runner.queue(BotTurnResult(outcome: .failed("boom"), reply: ""), on: "capable")
        fixture.online.value = true
        center.devicesChanged()
        XCTAssertEqual(center.notSent(id).map(\.text), ["Are you there?"])
        XCTAssertEqual(center.rows[id]?.filter { $0.kind == .person("Are you there?") }.count, 1)
        try await waitUntil { fixture.runner.sent.contains { $0.text.contains("Are you there?") } }
        try await waitUntil { !center.working.contains(id) }
        XCTAssertEqual(center.notSent(id).map(\.text), ["Are you there?"])

        let relaunched = try self.fixture(root: root, state: state)
        try await waitUntil { relaunched.runner.sent.contains { $0.text.contains("Are you there?") } }
        try await waitUntil { relaunched.center.notSent(id).isEmpty }
        try await waitUntil { relaunched.center.rows[id]?.contains { $0.kind == .bot("ok") } == true }
    }

    @MainActor private final class CallTasks: BotCallTasks {
        var delivered: [(text: String, sender: BotParty, task: String)] = []
        let task = BotParty.task(UUID().uuidString, name: "Release notes")
        func botCallTaskParties() -> [BotParty] { [task] }
        func botCallTaskParty(_ reference: String) -> BotParty? {
            reference == task.id || reference.caseInsensitiveCompare(task.name) == .orderedSame ? task : nil
        }
        func botCallContext(ofTask id: String) -> [BotCallLine] { [BotCallLine(speaker: "The person", text: "Draft v2")] }
        func botCallDeliver(_ text: String, from sender: BotParty, toTask id: String) async -> String? {
            delivered.append((text, sender, id))
            return nil
        }
        func botCallReply(ofTask id: String) async -> String? { "Task reply" }
        func botCallLastPersonMessage(ofTask id: String) -> Date? { nil }
        var projects: [String?] = ["Work"]
        var unasked = false
        func botCallTaskProjects(ofTask id: String) -> [String?] { projects }
        func botCallTaskRunsUnasked(_ id: String) -> Bool { unasked }
        func botCallOtherAIs() -> [BotOtherAI] {
            [BotOtherAI(harnessID: "capable", name: "Capable", model: "Model 1"),
             BotOtherAI(harnessID: "open", name: "Open", model: nil)]
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "call-project-" + UUID().uuidString)
        func botCallFolder(ofTask id: String) -> URL? { folder }
        func botCallHarness(ofTask id: String) -> String? { "capable" }
    }

    @MainActor private final class CallAgents: BotCallPersonalAgents {
        let hermes = BotParty(kind: .personalAgent, id: "hermes:one", name: "Hermes")
        let dot = BotParty(kind: .personalAgent, id: "dots:one", name: "Planner")
        var sent: [(text: String, to: BotParty)] = []
        var botCallConnected = true
        func botCallParties(of provider: PersonalAgentProviderID) -> [BotParty] { provider == .hermes ? [hermes] : [dot] }
        func botCallSend(_ text: String, to party: BotParty) async -> Bool {
            sent.append((text, party))
            return true
        }
        func botCallReply(of party: BotParty, after date: Date) async -> String? { "Hermes reply" }
    }

    private func makeBot(_ center: BotCenter, named name: String, projects: String? = "Work") throws -> String {
        center.useTemplate(.talk)
        center.sketch?.name = name
        if let projects { center.sketch?.access.insert(BotAccessItem(kind: .projects, name: projects)) }
        return try XCTUnwrap(center.create())
    }

    func testAMentionWakesOnlyTheCalledPartyAndTheOwnerReadsTheExchangeOnItsNextTurn() async throws {
        let fixture = try fixture()
        let center = fixture.center
        let tasks = CallTasks()
        let agents = CallAgents()
        center.tasks = tasks
        center.personalAgents = agents
        let ana = try makeBot(center, named: "Ana")
        let ben = try makeBot(center, named: "Ben")
        let owner = center.botParty(ana)
        XCTAssertEqual(center.callParties(in: owner).map(\.key),
                       ["other-ai:capable", "bot:" + ana, "bot:" + ben, "personal-agent:hermes:one", "task:" + tasks.task.id])
        XCTAssertEqual(center.otherAIModel(BotParty(kind: .otherAI, id: "capable", name: "Capable")), "Model 1")
        XCTAssertFalse(center.call("@Ana talk to yourself", in: owner))
        XCTAssertFalse(center.call("mail ben@example.com", in: owner))

        XCTAssertTrue(center.call("@ben what is on today?", in: owner))
        try await waitUntil { center.calls(in: owner).first?.callees.first?.status == .answered }
        let call = try XCTUnwrap(center.calls(in: owner).first)
        XCTAssertNil(call.caller)
        XCTAssertEqual(call.callees.map(\.party.id), [ben])
        XCTAssertEqual(call.callees.first?.reply, "ok")
        XCTAssertEqual(fixture.runner.sent.count, 1)
        XCTAssertTrue(fixture.runner.sent[0].text.contains("what is on today?"))
        XCTAssertEqual(try center.services.state.calls(answeredBy: center.botParty(ben)).map(\.id), [call.id])
        XCTAssertEqual(try center.services.state.unreadCalls(in: owner).map(\.id), [call.id])

        center.send("thanks", to: ana)
        try await waitUntil { fixture.runner.sent.count == 2 }
        XCTAssertTrue(fixture.runner.sent[1].text.contains("Others the person called here"))
        XCTAssertTrue(fixture.runner.sent[1].text.contains("what is on today?"))
        try await waitUntil { (try? center.services.state.unreadCalls(in: owner))?.isEmpty == true }

        XCTAssertTrue(center.call("@Release notes add the fix", in: owner))
        try await waitUntil { center.calls(in: owner).last?.callees.first?.reply == "Task reply" }
        XCTAssertEqual(tasks.delivered.map(\.task), [tasks.task.id])
        XCTAssertTrue(tasks.delivered[0].text.contains("add the fix"))

        XCTAssertTrue(center.call("@Hermes check the build", in: owner))
        try await waitUntil { center.calls(in: owner).last?.callees.first?.reply == "Hermes reply" }
        XCTAssertEqual(agents.sent.map(\.to), [agents.hermes])
        XCTAssertNotNil(TaskMessage.parse(agents.sent[0].text))
    }

    func testCallingSeveralAnswersOnceEachThenCrossReadsOnceAndTheOwnerReadsAllOfIt() async throws {
        let fixture = try fixture()
        let center = fixture.center
        let tasks = CallTasks()
        center.tasks = tasks
        let ana = try makeBot(center, named: "Ana")
        let ben = try makeBot(center, named: "Ben")
        let owner = center.botParty(ana)
        fixture.runner.answer = { launch, text in
            if text.contains("answered the same question") {
                return text.contains("Capable replied") ? BotTurnResult(outcome: .completed, reply: BotProactive.quietReply)
                    : BotTurnResult(outcome: .completed, reply: "One more point")
            }
            return text.contains("fail now") && launch?.botID == BotGroupCalls.otherAIBotID
                ? BotTurnResult(outcome: .failed("You've hit your usage limit"), reply: "") : nil
        }

        XCTAssertTrue(center.call("@Capable @Ben which day?", in: owner))
        try await waitUntil { center.calls(in: owner).first?.callees.count == 4
            && center.calls(in: owner).first?.callees.allSatisfy { !$0.status.isOpen } == true }
        try await Task.sleep(for: .milliseconds(200))
        let call = try XCTUnwrap(center.calls(in: owner).first)
        XCTAssertEqual(fixture.runner.sent.count, 4, "two answers and at most two additions, no third round")
        XCTAssertEqual(call.callees(in: 1).map(\.reply), ["ok", "ok"])
        XCTAssertEqual(call.callees(in: 2).filter { !$0.isQuiet }.map(\.reply), ["One more point"])
        XCTAssertTrue(fixture.runner.sent.contains { $0.text.contains("at the same time") })
        XCTAssertFalse(BotChatRows.callRows(call, botID: ana).contains { row in
            if case let .guest(callee) = row.kind { callee.round == 2 && callee.isQuiet } else { false }
        })
        let launch = try XCTUnwrap(fixture.runner.launches.first { $0.botID == BotGroupCalls.otherAIBotID })
        XCTAssertFalse(launch.attachesTools)
        XCTAssertTrue(launch.policy.turnsOffConnectors && launch.policy.blocksShellAndWeb)
        XCTAssertFalse(launch.policy.readsOnly, "this agent cannot keep a folder read only")
        XCTAssertNotEqual(launch.workingFolder, tasks.folder)

        center.send("thanks", to: ana)
        try await waitUntil { fixture.runner.sent.count == 5 }
        XCTAssertTrue(fixture.runner.sent[4].text.contains("Ben replied: ok"))
        XCTAssertTrue(fixture.runner.sent[4].text.contains("Capable added after reading the others: One more point"))
        XCTAssertFalse(fixture.runner.sent[4].text.contains(BotProactive.quietReply))

        XCTAssertTrue(center.call("@Capable @Ben fail now", in: owner))
        try await waitUntil { center.calls(in: owner).last?.callees(in: 1).allSatisfy { !$0.status.isOpen } == true }
        let failed = try XCTUnwrap(center.calls(in: owner).last?.callees.first { $0.status == .failed })
        XCTAssertEqual(failed.party.kind, .otherAI)
        XCTAssertEqual(failed.reply, "You've hit your usage limit")
        XCTAssertEqual(fixture.runner.launches.filter { $0.botID == BotGroupCalls.otherAIBotID }.count, 1,
                       "the same conversation keeps its sub-session")
        fixture.runner.answer = nil
        center.retry(failed)
        try await waitUntil { center.calls(in: owner).last?.callees.count == 4
            && center.calls(in: owner).last?.callees.allSatisfy { !$0.status.isOpen } == true }

        fixture.runner.holdSends()
        XCTAssertTrue(center.call("@Capable @Ben slow one", in: owner))
        try await waitUntil { fixture.runner.isWaitingAtGate() }
        let slow = try XCTUnwrap(center.calls(in: owner).last)
        center.stopCall(slow.id)
        fixture.runner.releaseSends()
        try await waitUntil { (try? center.services.state.call(slow.id))?.callees.allSatisfy { $0.status == .stopped } == true }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try center.services.state.call(slow.id)?.callees(in: 2).count, 0)

        let parties = center.callParties(in: owner)
        let typed = "@Capable @Ben @Release notes @"
        let token = ComposerMentionToken(location: (typed as NSString).length - 1, length: 1, query: "")
        XCTAssertTrue(ComposerMentionParties.available(parties, text: typed, typing: token).isEmpty)
        XCTAssertTrue(ComposerMentionParties.isFull(parties, text: typed, typing: token))
        XCTAssertFalse(ComposerMentionParties.isFull(parties, text: "@Ben @", typing: ComposerMentionToken(
            location: 5, length: 1, query: "")))
        XCTAssertEqual(ComposerMentionParties.available(parties, text: "@Ben @", typing: ComposerMentionToken(
            location: 5, length: 1, query: "")).count, parties.count - 1)
        XCTAssertEqual(BotGroupCalls.callees(in: "@Ana @Ben @Capable @Release notes hi", among: parties, owner: owner).count,
                       BotGroupCalls.maximumCallees)
    }

    func testCallingTheOwnerAsksAReadOnlyCopyAndStoppingOrClosingLeavesNothingRunning() async throws {
        let fixture = try fixture()
        let center = fixture.center
        let tasks = CallTasks()
        center.tasks = tasks
        let ana = try makeBot(center, named: "Ana")
        let ben = try makeBot(center, named: "Ben")
        let owner = center.botParty(ana)
        for quiet in ["[[nothing-to-report]]", " **[[Nothing-To-Report]]** ", "\"[[ nothing-to-report ]]\"",
                      "`[[NOTHING-TO-REPORT]]`!", "[[nothing-to-report]];"] {
            XCTAssertTrue(BotProactive.isQuietToken(quiet), quiet)
        }
        XCTAssertFalse(BotProactive.isQuietToken("[[nothing-to-report]] but one more thing"))
        fixture.runner.answer = { _, text in
            text.contains("answered the same question")
                ? BotTurnResult(outcome: .completed, reply: " **[[Nothing-To-Report]]**") : nil
        }
        let settled: (BotCall?) -> Bool = { call in
            call?.callees.count == 4 && call?.callees.allSatisfy { !$0.status.isOpen } == true
        }

        XCTAssertTrue(center.call("@Ana @Ben which day?", in: owner))
        try await waitUntil { settled(center.calls(in: owner).first) }
        let call = try XCTUnwrap(center.calls(in: owner).first)
        XCTAssertEqual(call.callees(in: 2).map(\.isQuiet), [true, true])
        XCTAssertFalse(fixture.runner.sent.contains { fixture.runner.launchBySession[$0.session.sessionID]?.botID == ana },
                       "the owner's own session is never woken by a call")
        XCTAssertTrue(fixture.runner.launches.contains { $0.botID == BotGroupCalls.otherAIBotID && $0.harnessID == "capable" })
        try await waitUntil { center.rows[ana]?.filter { if case .guest = $0.kind { true } else { false } }.count == 2 }
        XCTAssertFalse(center.rows[ana]?.contains { row in
            switch row.kind {
            case .incoming, .bot: true
            default: false
            }
        } ?? true)
        let benSaid = center.rows[ben]?.compactMap { row -> String? in if case let .bot(text) = row.kind { text } else { nil } }
        XCTAssertEqual(benSaid, ["ok"], "a quiet cross-read stays out of the called bot's own conversation")

        XCTAssertTrue(center.call("@Release notes @Capable which day?", in: tasks.task))
        try await waitUntil { settled(center.calls(in: tasks.task).last) }
        XCTAssertTrue(tasks.delivered.isEmpty, "the task that owns the conversation is not steered")

        let late = center.botParty(ben)
        let key = BotOtherAISessions.Key(conversation: late.key, party: "other-ai:capable")
        fixture.runner.answer = { _, text in
            text.contains("first try") ? BotTurnResult(outcome: .failed("You've hit your usage limit"), reply: "") : nil
        }
        XCTAssertTrue(center.call("@Capable first try", in: late))
        try await waitUntil { center.calls(in: late).last?.callees.first?.status == .failed }
        XCTAssertFalse(center.otherAIs.isSeeded(key), "a failed first call seeds again on retry")
        fixture.runner.answer = nil
        center.retry(try XCTUnwrap(center.calls(in: late).last?.callees.first))
        try await waitUntil { center.calls(in: late).last?.callees.first?.status == .answered }
        XCTAssertTrue(center.otherAIs.isSeeded(key))

        let sentBefore = fixture.runner.sent.count
        let stopping = center.botParty(try makeBot(center, named: "Cy"))
        fixture.runner.pause(at: "start")
        XCTAssertTrue(center.call("@Capable slow one", in: stopping))
        try await waitUntil { fixture.runner.isPaused() }
        center.stopCall(try XCTUnwrap(center.calls(in: stopping).last?.id))
        fixture.runner.resumePaused()
        try await waitUntil { fixture.runner.stopped.contains { fixture.runner.launchBySession[$0.sessionID]?.botID
            == BotGroupCalls.otherAIBotID && $0 == fixture.runner.stopped.last } }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(fixture.runner.sent.count, sentBefore, "a sub-session stopped while starting sends nothing")

        let asked = BotCall(conversation: owner, caller: center.botParty(ben), text: "check", chainID: owner.key,
                            createdAt: Date(), callees: [BotCallee(party: center.botParty(ben), status: .failed)])
        try center.services.state.insertCall(asked)
        center.refreshCalls(owner)
        let failed = try XCTUnwrap(center.calls(in: owner).first { $0.id == asked.id }?.callees.first)
        XCTAssertFalse(center.mayRetry(failed))
        center.retry(failed)
        XCTAssertEqual(try center.services.state.call(asked.id)?.callees.first?.status, .failed)

        center.closeCalls(in: tasks.task, deletes: true)
        XCTAssertEqual(try center.services.state.calls(in: tasks.task).count, 0)
    }

    func testBotsAndTasksMessageEachOtherAndSixExchangesWithoutThePersonPauseThemAll() async throws {
        let fixture = try fixture()
        let center = fixture.center
        let tasks = CallTasks()
        let agents = CallAgents()
        center.tasks = tasks
        center.personalAgents = agents
        let ana = try makeBot(center, named: "Ana")
        let ben = try makeBot(center, named: "Ben")
        let cy = try makeBot(center, named: "Cy")
        let sender = center.botParty(ana)
        let chain = sender.key

        XCTAssertNil(center.messageTarget(tasks.task.id, from: tasks.task), "task to task keeps its own path")
        XCTAssertEqual(center.messageTarget(tasks.task.id, from: sender), tasks.task)
        XCTAssertEqual(center.messageTarget("ben", from: tasks.task), center.botParty(ben))
        XCTAssertEqual(center.messageTarget("Hermes", from: tasks.task)?.id, "hermes:one")
        guard case .refused = await center.message("hi", from: sender, to: sender, chainID: chain, readsExternalContent: false,
                                             returnsReply: false) else { return XCTFail("Messaged itself") }
        guard case .refused = await center.message("hi", from: sender, to: agents.dot, chainID: chain,
                                             readsExternalContent: false, returnsReply: false) else {
            return XCTFail("Reached Dots without the person")
        }

        let targets = [center.botParty(ben), center.botParty(cy), tasks.task]
        for index in 0..<BotLimits.exchangesWithoutPerson {
            guard case .sent = await center.message("step \(index)", from: sender, to: targets[index % 3], chainID: chain,
                                              readsExternalContent: false, returnsReply: false) else {
                return XCTFail("Held too early at \(index)")
            }
        }
        guard case .held = await center.message("one more", from: sender, to: center.botParty(ben), chainID: chain,
                                          readsExternalContent: false, returnsReply: false) else {
            return XCTFail("Seventh exchange was not held")
        }
        XCTAssertEqual(center.held(in: sender), 1)
        try await waitUntil { fixture.runner.sent.count == 4 }
        XCTAssertFalse(fixture.runner.sent.contains { $0.text.contains("one more") })

        center.continueChain(in: sender)
        XCTAssertEqual(center.held(in: sender), 0)
        try await waitUntil { fixture.runner.sent.contains { $0.text.contains("one more") } }
        try await waitUntil { (try? center.services.state.exchangeChain(chain))?.count == 2 }

        for index in 0..<BotLimits.exchangesWithoutPerson {
            _ = await center.message("again \(index)", from: sender, to: tasks.task, chainID: chain, readsExternalContent: false,
                               returnsReply: false)
        }
        XCTAssertEqual(center.held(in: sender), 2)
        center.stopChain(in: sender)
        XCTAssertEqual(center.held(in: sender), 0)
        XCTAssertEqual(try center.services.state.calls(in: sender).last?.callees.first?.status, .stopped)

        center.send("new topic", to: ana)
        try await waitUntil { try center.services.state.exchangeChain(chain)?.count ?? 0 == 0 }
    }

    func testABotDraftsForDotsAndOnlyAButtonSendsIt() async throws {
        let fixture = try fixture()
        let center = fixture.center
        let agents = CallAgents()
        center.personalAgents = agents
        let ana = try makeBot(center, named: "Ana")
        let dot = try XCTUnwrap(center.dotsAgent("Planner"))
        guard case let .success(draft) = await center.proposeDots("Plan Friday", to: dot, botID: ana) else {
            return XCTFail("No draft")
        }
        XCTAssertEqual(draft.content.kind, .message)
        XCTAssertTrue(agents.sent.isEmpty)
        let gate = try XCTUnwrapAsync(await center.gate(for: ana))
        do {
            _ = try await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint, by: .word)
            XCTFail("Approved by word")
        } catch let refusal as BotDraftRefusal {
            XCTAssertEqual(refusal, .needsCheck)
        }
        XCTAssertTrue(agents.sent.isEmpty)
        XCTAssertTrue(center.takesDraftMessage(draft.content, botID: ana))
        let sent = await center.sendDraftMessage(draft.content, sendID: draft.sendID, botID: ana)
        XCTAssertTrue(sent)
        XCTAssertEqual(agents.sent.map(\.to), [dot])
    }

    func testABotReachesOnlyItsProjectsTasksAndRiskyMessagesWaitForTheButton() async throws {
        let fixture = try fixture()
        let center = fixture.center
        let tasks = CallTasks()
        center.tasks = tasks
        let ana = try makeBot(center, named: "Ana", projects: nil)
        center.useTemplate(.talk)
        center.sketch?.name = "Ben"
        center.sketch?.access.insert(BotAccessItem(kind: .projects, name: "Work"))
        center.sketch?.access.insert(BotAccessItem(kind: .mail, name: "me@example.com"))
        let ben = try XCTUnwrap(center.create())
        XCTAssertNil(center.messageTarget(tasks.task.id, from: center.botParty(ana)))
        guard case .refused = await center.message("run it", from: center.botParty(ana), to: tasks.task,
                                                   chainID: "bot:" + ana, readsExternalContent: false,
                                                   returnsReply: false) else { return XCTFail("Reached another project") }

        let sender = center.botParty(ben)
        func pressSend(_ botID: String) async throws -> Bool {
            let draft = try XCTUnwrap(center.services.state.drafts(botID: botID, statuses: [.waiting]).last)
            _ = try center.services.state.changeDraft(draft.id) { $0.status = .sending }
            return await center.sendDraftMessage(draft.content, sendID: draft.sendID, botID: botID)
        }
        BotTurnContexts.shared.begin(.person("Deploy it"), botID: ben, source: nil)
        tasks.unasked = true
        guard case .drafted = await center.message("deploy", from: sender, to: tasks.task, chainID: sender.key,
                                                   readsExternalContent: false, returnsReply: false) else {
            return XCTFail("Sent to a task that runs without asking")
        }
        BotTurnContexts.shared.end(botID: ben)
        tasks.unasked = false
        XCTAssertTrue(tasks.delivered.isEmpty)
        let card = try XCTUnwrap(center.services.state.drafts(botID: ben).first)
        XCTAssertEqual(card.content.channel, BotMessageText.taskChannel)
        XCTAssertTrue(card.content.kind.sendsOnlyByButton)
        let sentClean = try await pressSend(ben)
        XCTAssertTrue(sentClean)
        try await waitUntil { tasks.delivered.count == 1 }
        XCTAssertFalse(try center.services.state.delegationIsTainted(botID: ben, targetID: tasks.task.id))

        center.useTemplate(.talk)
        center.sketch?.name = "Cy"
        center.sketch?.access.insert(BotAccessItem(kind: .projects, name: "Work"))
        let cy = try XCTUnwrap(center.create())
        BotTurnContexts.shared.begin(.person("Pass it on"), botID: cy, source: nil)
        BotTurnContexts.shared.noteExternalContent(botID: cy)
        guard case .drafted = await center.message("from mail", from: center.botParty(cy), to: tasks.task,
                                                   chainID: center.botParty(cy).key, readsExternalContent: true,
                                                   returnsReply: false) else {
            return XCTFail("Sent after reading outside content")
        }
        BotTurnContexts.shared.end(botID: cy)
        let sentTainted = try await pressSend(cy)
        XCTAssertTrue(sentTainted)
        try await waitUntil { tasks.delivered.count == 2 }
        XCTAssertTrue(try center.services.state.delegationIsTainted(botID: cy, targetID: tasks.task.id))

        guard case .sent = await center.message("plain", from: sender, to: tasks.task, chainID: sender.key,
                                                readsExternalContent: false, returnsReply: false) else {
            return XCTFail("A plain message waited")
        }
        try await waitUntil { tasks.delivered.count == 3 }
    }

    func testCallsReachTheActiveWindowsPersonalAgentsAndMoveToAnotherWindowWhenItCloses() async throws {
        let center = try fixture().center
        let first = CallAgents(), second = CallAgents()
        let firstWindow = UUID(), secondWindow = UUID()
        center.useAgents(first, in: firstWindow)
        center.useAgents(second, in: secondWindow)
        center.activeWindow = secondWindow
        XCTAssertTrue(center.personalAgents === second)
        second.botCallConnected = false
        XCTAssertTrue(center.personalAgents === first)
        second.botCallConnected = true
        center.activeWindow = firstWindow
        XCTAssertTrue(center.personalAgents === first)
        center.activeWindow = secondWindow
        center.dropAgents(second)
        XCTAssertTrue(center.personalAgents === first)

        let ana = try makeBot(center, named: "Ana")
        XCTAssertTrue(center.callParties(in: center.botParty(ana)).contains { $0.key == "personal-agent:hermes:one" })
        let dot = try XCTUnwrap(center.dotsAgent("Planner"))
        let sent = await center.sendToDots("Plan Friday", to: dot)
        XCTAssertTrue(sent)
        XCTAssertEqual(first.sent.map(\.to), [dot])
        XCTAssertTrue(second.sent.isEmpty)
    }

    func testAHeldChainShowsItsCardWhereThePersonLastSpokeAndWhereItWaits() async throws {
        let fixture = try fixture()
        let center = fixture.center
        center.tasks = CallTasks()
        let ana = try makeBot(center, named: "Ana")
        let ben = try makeBot(center, named: "Ben")
        let task = BotParty.task(UUID().uuidString, name: "Notes")
        let chain = task.key
        for index in 0...BotLimits.exchangesWithoutPerson {
            _ = await center.message("step \(index)", from: center.botParty(ana), to: center.botParty(ben), chainID: chain,
                                     readsExternalContent: false, returnsReply: false)
        }
        XCTAssertEqual(center.held(in: task), 1)
        XCTAssertEqual(center.held(in: center.botParty(ana)), 1)
        center.continueChain(in: center.botParty(ana))
        XCTAssertEqual(center.held(in: task), 0)
        try await waitUntil { fixture.runner.sent.contains { $0.text.contains("step 6") } }
    }
}

@MainActor @Observable
private final class LateBots {
    var center: BotCenter?
}

private struct LateBotsWindow: View {
    let late: LateBots
    let windows: SplitWindows
    let mailbox: MailboxCenter
    let notes: NoteBook
    @State private var own: SplitStore?
    @State private var mail = MailWindowState()

    var body: some View {
        Color.clear.syncsWindowPlaces(own: $own, windows: windows, mail: mail, mailbox: mailbox, notes: notes,
                                      bots: late.center, leaving: { _ in })
    }
}
