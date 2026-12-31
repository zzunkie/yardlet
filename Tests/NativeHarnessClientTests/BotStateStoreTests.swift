import CSQLite
import Foundation
import XCTest
@testable import NativeHarnessClient

final class BotStateStoreTests: XCTestCase {
    func testMemoriesAreSharedOrKeptPerBotWithTheirOrigin() throws {
        let store = try BotStateStore(url: nil)
        try store.registerBot("a", workspaceID: "home")
        try store.registerBot("b", workspaceID: "home")
        try store.registerBot("c", workspaceID: "work")
        let source = BotSourceRef(taskID: "task-1", position: 12)
        let fact = try store.remember("I drink no coffee.", scope: .aboutMe, botID: "a", provenance: .person, source: source)
        try store.remember("Planning the trip to Busan", scope: .currentState, botID: "a", provenance: .botInference)
        let fromMail = try store.remember("Invoice due Friday", scope: .currentState, botID: "b", provenance: .external)

        XCTAssertEqual(fact.status, .active)
        XCTAssertEqual(fact.source, source)
        XCTAssertNil(fact.botID)
        XCTAssertEqual(fact.originBotID, "a")
        XCTAssertEqual(fromMail.status, .pendingConfirmation)
        XCTAssertEqual(try store.memories(forBot: "a").map(\.text), ["I drink no coffee.", "Planning the trip to Busan"])
        XCTAssertEqual(try store.memories(forBot: "b").map(\.text), ["I drink no coffee.", "Invoice due Friday"])
        XCTAssertEqual(try store.memories(forBot: "c").map(\.text), [])
        XCTAssertEqual(try store.remember("i drink NO coffee", scope: .aboutMe, botID: "b", provenance: .person).id, fact.id)
        XCTAssertEqual(try store.remember("Invoice due Friday!", scope: .currentState, botID: "b", provenance: .person).status,
                       .pendingConfirmation)
        XCTAssertEqual(try store.memory(fact.id)?.provenance, .person)
    }

    func testForgottenMemoriesStayForgottenUntilThePersonSaysOtherwise() throws {
        let store = try BotStateStore(url: nil)
        try store.registerBot("a", workspaceID: "home")
        let memory = try store.remember("Sister's name is Mina", scope: .aboutMe, botID: "a", provenance: .person)
        try store.forgetMemory(memory.id)
        XCTAssertEqual(try store.memories(forBot: "a"), [])
        XCTAssertEqual(try store.memories(forBot: "a", includingForgotten: true).map(\.status), [.forgotten])
        XCTAssertThrowsError(try store.remember("sister's name is mina.", scope: .aboutMe, botID: "a", provenance: .botInference))
        XCTAssertThrowsError(try store.remember("Sister's name is Mina", scope: .aboutMe, botID: "a", provenance: .external,
                                                overridingForgotten: true))
        let other = try store.remember("Brother is Joon", scope: .aboutMe, botID: "a", provenance: .person)
        XCTAssertThrowsError(try store.updateMemory(other.id, text: "Sister's name is Mina"))
        let again = try store.remember("Sister's name is Mina", scope: .aboutMe, botID: "a", provenance: .person,
                                       overridingForgotten: true)
        XCTAssertEqual(again.id, memory.id)
        XCTAssertEqual(again.status, .active)
    }

    func testMemoryChangesCanBeUndoneOneByOneOrAsABatch() throws {
        let store = try BotStateStore(url: nil)
        try store.registerBot("a", workspaceID: "home")
        let start = try store.memoryRevision()
        let memory = try store.remember("Moving in March", scope: .currentState, botID: "a", provenance: .person)
        try store.updateMemory(memory.id, text: "Moving in April")
        XCTAssertGreaterThan(try store.memoryRevision(), start)
        try store.undoLastMemoryChange(memory.id)
        XCTAssertEqual(try store.memory(memory.id)?.text, "Moving in March")
        try store.undoLastMemoryChange(memory.id)
        XCTAssertNil(try store.memory(memory.id))

        let kept = try store.remember("Prefers mornings", scope: .currentState, botID: "a", provenance: .person)
        try store.updateMemory(kept.id, text: "Prefers early mornings", batchID: "night")
        let added = try store.remember("Training for a 10k", scope: .currentState, botID: "a", provenance: .botInference,
                                       batchID: "night")
        try store.undoMemoryBatch("night")
        XCTAssertEqual(try store.memories(forBot: "a").map(\.text), ["Prefers mornings"])
        XCTAssertNil(try store.memory(added.id))
        try store.confirmMemory(kept.id)
    }

    func testAChangeAMemoryDeltaCannotSaySendsTheWholeMemoryToEverySessionThatSeesTheLine() throws {
        let store = try BotStateStore(url: nil)
        for bot in ["a", "b", "c"] {
            try store.registerBot(bot, workspaceID: bot == "c" ? "work" : "home")
            try store.linkSession(BotSessionLink(botID: bot, taskID: "task-" + bot, harnessID: "agent", accountID: nil,
                                                 sessionID: nil, updatedAt: Date()))
        }
        func delivered() throws {
            for bot in ["a", "b", "c"] {
                try store.markDelivered(botID: bot, taskID: "task-" + bot, definitionRevision: nil,
                                        memoryRevision: try store.memoryRevision(), full: true)
            }
        }
        func full() throws -> [String] {
            try ["a", "b", "c"].flatMap { try store.sessionLinks(botID: $0) }.filter(\.needsFullDelivery).map(\.taskID).sorted()
        }
        let city = try store.remember("Lives in Seoul", scope: .aboutMe, botID: "a", provenance: .person)
        let trip = try store.remember("Planning a trip", scope: .currentState, botID: "a", provenance: .botInference)
        let mail = try store.remember("Invoice due Friday", scope: .aboutMe, botID: "b", provenance: .external)
        try delivered()

        try store.updateMemory(city.id, text: "Lives in Busan", batchID: "move")
        XCTAssertEqual(try full(), ["task-a", "task-b"])
        try delivered()
        try store.undoMemoryBatch("move")
        XCTAssertEqual(try full(), ["task-a", "task-b"])
        try delivered()
        try store.updateMemory(trip.id, text: "Planning a trip to Jeju")
        XCTAssertEqual(try full(), ["task-a"])
        try delivered()

        try store.confirmMemory(mail.id)
        try store.forgetMemory(trip.id)
        XCTAssertEqual(try full(), [], "a delta already says a confirmed or forgotten line")
        try store.undoLastMemoryChange(mail.id)
        XCTAssertEqual(try store.memory(mail.id)?.status, .pendingConfirmation)
        XCTAssertEqual(try full(), ["task-a", "task-b"])
        try delivered()

        let pet = try store.remember("Has a cat", scope: .aboutMe, botID: "a", provenance: .person, batchID: "pet")
        try delivered()
        try store.forgetMemory(pet.id)
        XCTAssertEqual(try full(), [])
        try store.undoMemoryBatch("pet")
        XCTAssertEqual(try store.memory(pet.id)?.status, .forgotten, "undoing the first write took the later forget away")
        XCTAssertEqual(try full(), [])
        try delivered()

        let lang = try store.remember("Likes C#", scope: .aboutMe, botID: "a", provenance: .person)
        try store.forgetMemory(lang.id)
        try delivered()
        try store.remember("Likes C", scope: .aboutMe, botID: "a", provenance: .person, overridingForgotten: true)
        XCTAssertEqual(try full(), ["task-a", "task-b"])
        let before = try store.memoryRevision()
        try store.updateMemory(city.id, text: "Lives in Incheon")
        try store.markDelivered(botID: "a", taskID: "task-a", definitionRevision: nil, memoryRevision: before, full: true)
        XCTAssertEqual(try full(), ["task-a", "task-b"], "a delivery sent before the change cleared it")
    }

    func testPromisesActivityAndSessionLinksAreKept() throws {
        let store = try BotStateStore(url: nil)
        try store.registerBot("a", workspaceID: "home")
        let promise = try store.addPromise(botID: "a", title: "Remind", task: "Remind me about the dentist",
                                           whenSpec: "tomorrow 09:00", source: BotSourceRef(taskID: "t", position: 3))
        for _ in 0..<BotLimits.failuresBeforePause {
            try store.recordPromiseFiring(promise.id, succeeded: false, outcome: "device asleep")
        }
        let paused = try XCTUnwrap(try store.promises(botID: "a").first)
        XCTAssertEqual(paused.status, .paused)
        XCTAssertEqual(paused.consecutiveFailures, 3)
        XCTAssertEqual(paused.source, BotSourceRef(taskID: "t", position: 3))
        try store.updatePromise(promise.id) { $0.status = .completed }
        XCTAssertEqual(try store.promises(botID: "a", statuses: [.open]), [])

        let sent = try store.recordActivity(botID: "a", kind: "mail.sent", summary: "Replied to Kim", targetRef: "msg-1",
                                            idempotencyKey: "send-1")
        XCTAssertEqual(try store.recordActivity(botID: "a", kind: "mail.sent", summary: "Again", idempotencyKey: "send-1").id, sent.id)
        try store.recordActivity(botID: "a", kind: "task.created", summary: "Opened a task")
        XCTAssertEqual(try store.activity(botID: "a").map(\.summary), ["Replied to Kim", "Opened a task"])

        try store.linkSession(BotSessionLink(botID: "a", taskID: "task", harnessID: "agent-a", accountID: nil,
                                             sessionID: "s1", updatedAt: Date()))
        try store.markDelivered(botID: "a", taskID: "task", definitionRevision: 4, memoryRevision: nil)
        try store.markDelivered(botID: "a", taskID: "task", definitionRevision: nil, memoryRevision: 9)
        let link = try XCTUnwrap(try store.sessionLinks(botID: "a").first)
        XCTAssertEqual(link.lastDeliveredDefinitionRevision, 4)
        XCTAssertEqual(link.lastDeliveredMemoryRevision, 9)
        XCTAssertThrowsError(try store.markDelivered(botID: "a", taskID: "other", definitionRevision: 1, memoryRevision: 1))
        XCTAssertThrowsError(try store.recordActivity(botID: "nobody", kind: "x", summary: "y"))
        XCTAssertTrue(link.needsFullDelivery)
        try store.markDelivered(botID: "a", taskID: "task", definitionRevision: nil, memoryRevision: nil, promiseRevision: 7,
                                full: true)
        XCTAssertEqual(try store.currentSession(botID: "a")?.lastDeliveredPromiseRevision, 7)
        XCTAssertEqual(try store.currentSession(botID: "a")?.needsFullDelivery, false)
        try store.markNeedsFullDelivery(botID: "a", taskID: "task")
        XCTAssertEqual(try store.currentSession(botID: "a")?.needsFullDelivery, true)
        try store.linkSession(BotSessionLink(botID: "a", taskID: "next", harnessID: "agent-b", accountID: "work",
                                             sessionID: "s2", updatedAt: Date()))
        XCTAssertEqual(try store.currentSession(botID: "a")?.sessionID, "s2")
        XCTAssertEqual(try store.sessionLinks(botID: "a").filter(\.isCurrent).map(\.taskID), ["next"])
        let revision = try store.promiseRevision()
        try store.updatePromise(promise.id) { $0.title = "Remind again" }
        XCTAssertGreaterThan(try store.promiseRevision(), revision)
        XCTAssertEqual(try store.promises(botID: "a").first?.revision, try store.promiseRevision())
    }

    func testAFailedOrUnfinishedWriteLeavesNothingBehind() throws {
        let fixture = try BotFixture()
        let url = BotStateStore.url(in: fixture.root)
        try fixture.state.registerBot("a", workspaceID: "home")
        XCTAssertThrowsError(try fixture.state.locked {
            try fixture.state.database.run("INSERT INTO activity (id, bot_id, timestamp, kind, summary) VALUES ('x', 'a', 0, 'k', 's');")
            try fixture.state.database.run("INSERT INTO activity (id, bot_id, timestamp, kind, summary) VALUES ('x', 'a', 0, 'k', 's');")
        })
        XCTAssertEqual(try fixture.state.activity(botID: "a"), [])

        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "BEGIN IMMEDIATE; INSERT INTO bots (bot_id, workspace_id, created_at) VALUES ('ghost', 'home', 0);",
                                    nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)
        fixture.state.close()

        let reopened = try BotStateStore(url: url)
        XCTAssertEqual(try reopened.botIDs(), ["a"])
        try reopened.recordActivity(botID: "a", kind: "k", summary: "after reopening")
        XCTAssertEqual(try reopened.activity(botID: "a").count, 1)
        try reopened.database.run("INSERT INTO schema_version (version) VALUES (99);")
        reopened.close()
        XCTAssertThrowsError(try BotStateStore(url: url)) { XCTAssertEqual($0 as? BotStateStoreError, .newerVersion) }
    }

    func testACallKeepsEveryCalleeAndRoundAndTheChainCountsEveryParty() throws {
        let store = try BotStateStore(url: nil)
        let owner = BotParty.bot("ana", name: "Ana")
        let ben = BotParty.bot("ben", name: "Ben")
        let task = BotParty.task(UUID().uuidString, name: "Notes")
        let hermes = BotParty(kind: .personalAgent, id: "hermes:one", name: "Hermes")
        let call = BotCall(conversation: owner, caller: nil, text: "@Ben @Notes look", chainID: owner.key,
                           createdAt: Date(timeIntervalSince1970: 10),
                           callees: [BotCallee(party: ben), BotCallee(party: task), BotCallee(party: hermes, round: 2)])
        try store.insertCall(call)
        try store.settleCallee(callID: call.id, party: task, status: .answered, reply: "done")
        let read = try XCTUnwrap(try store.call(call.id))
        XCTAssertEqual(read.callees.map(\.party), [ben, task, hermes])
        XCTAssertEqual(read.rounds, [1, 2])
        XCTAssertEqual(read.callees(in: 1).map(\.status), [.waiting, .answered])
        XCTAssertEqual(read.callees[1].reply, "done")
        XCTAssertEqual(try store.calls(answeredBy: task).map(\.id), [call.id])
        XCTAssertEqual(try store.unreadCalls(in: owner), [], "Unread only once nobody is still answering")
        try store.settleCallee(callID: call.id, party: ben, status: .failed)
        try store.settleCallee(callID: call.id, party: hermes, round: 2, status: .answered, reply: "ok")
        XCTAssertEqual(try store.unreadCalls(in: owner).map(\.id), [call.id])
        try store.markCallsRead([call.id])
        XCTAssertEqual(try store.unreadCalls(in: owner), [])

        for count in 1...BotLimits.exchangesWithoutPerson {
            XCTAssertEqual(try store.claimExchange(owner.key), .allowed(count: count))
        }
        XCTAssertEqual(try store.claimExchange(owner.key), .paused)
        XCTAssertNotNil(try store.exchangeChain(owner.key)?.pausedAt)
        try store.resetExchanges(owner.key)
        XCTAssertEqual(try store.claimExchange(owner.key), .allowed(count: 1))

        try store.deleteBot("ana", includingSharedMemories: true)
        XCTAssertNil(try store.call(call.id))
        XCTAssertNil(try store.exchangeChain(owner.key))
    }

    func testDeletingABotShowsWhatGoesAndKeepsSharedMemories() throws {
        let fixture = try BotFixture()
        let created = Date(timeIntervalSince1970: 1_800_000_000)
        try fixture.definitions.create(.new(BotDefinition(name: "Watch")), instructions: "Watch prices.", workspaceID: "home",
                                       botID: "watch")
        try fixture.definitions.create(.new(BotDefinition(name: "Day")), instructions: "", workspaceID: "home", botID: "day")
        let parent = fixture.root.appending(path: "Yardlet", directoryHint: .isDirectory)
        let folder = try BotWorkingFolders.allocate(named: "Watch", in: parent, date: created)
        try fixture.state.setWorkingFolder(folder, botID: "watch")
        try Data(repeating: 1, count: 10).write(to: folder.appending(path: "notes.txt"))
        let shared = try fixture.state.remember("Lives in Seoul", scope: .aboutMe, botID: "watch", provenance: .person)
        try fixture.state.remember("Tracking a camera", scope: .currentState, botID: "watch", provenance: .person)
        try fixture.state.addPromise(botID: "watch", title: "Check", task: "Check the price", whenSpec: "daily")

        let preview = try fixture.definitions.deletionPreview(botID: "watch")
        XCTAssertEqual(preview.definitionFiles, ["bot.yaml", "instructions.md"])
        XCTAssertEqual(preview.state.currentStateMemories, 1)
        XCTAssertEqual(preview.state.sharedMemoriesFromBot, 1)
        XCTAssertEqual(preview.state.promises, 1)
        XCTAssertEqual(preview.state.definitionRevisions, 1)
        XCTAssertEqual(preview.workingFolderFiles, 1)
        XCTAssertEqual(preview.workingFolderBytes, 10)

        try fixture.definitions.deleteBot(preview)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: preview.definitionFolder.path(percentEncoded: false)))
        XCTAssertEqual(try fixture.state.botIDs(), ["day"])
        XCTAssertEqual(try fixture.state.memories(forBot: "day").map(\.id), [shared.id])
        XCTAssertNil(try fixture.state.memory(shared.id)?.originBotID)
        XCTAssertNil(try fixture.state.activeRevision(botID: "watch"))
    }

    func testANewerDatabaseIsLeftExactlyAsItWas() throws {
        let fixture = try BotFixture()
        let url = fixture.root.appending(path: "newer.sqlite3")
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "CREATE TABLE schema_version (version INTEGER NOT NULL); INSERT INTO schema_version VALUES (99);",
                                    nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)
        let before = try Data(contentsOf: url)
        XCTAssertThrowsError(try BotStateStore(url: url)) { XCTAssertEqual($0 as? BotStateStoreError, .newerVersion) }
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path(percentEncoded: false) + "-wal"))
    }

    func testAFirstVersionDatabaseKeepsItsRowsAndGainsDeliveryState() throws {
        let fixture = try BotFixture()
        let url = fixture.root.appending(path: "first.sqlite3")
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, """
            CREATE TABLE schema_version (version INTEGER NOT NULL); INSERT INTO schema_version VALUES (1);
            CREATE TABLE bots (bot_id TEXT PRIMARY KEY, workspace_id TEXT NOT NULL, created_at REAL NOT NULL,
                active_revision_id INTEGER, working_folder TEXT);
            CREATE TABLE promises (id TEXT PRIMARY KEY, bot_id TEXT NOT NULL, title TEXT NOT NULL, task TEXT NOT NULL,
                when_spec TEXT NOT NULL, scheduled_task_id TEXT, source_task_id TEXT, source_position INTEGER,
                status TEXT NOT NULL, consecutive_failures INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL,
                updated_at REAL NOT NULL, last_fired_at REAL, last_outcome TEXT);
            CREATE TABLE session_links (bot_id TEXT NOT NULL, task_id TEXT NOT NULL, harness_id TEXT NOT NULL,
                account_id TEXT, session_id TEXT, last_delivered_definition_revision INTEGER,
                last_delivered_memory_revision INTEGER, updated_at REAL NOT NULL, PRIMARY KEY (bot_id, task_id));
            INSERT INTO bots VALUES ('a', 'home', 0, NULL, NULL);
            INSERT INTO promises VALUES ('p', 'a', 'Call', 'Call mom', 'Sunday', NULL, NULL, NULL, 'open', 0, 0, 0, NULL, NULL);
            INSERT INTO session_links VALUES ('a', 't', 'agent', NULL, 's', 3, 5, 0);
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)
        let store = try BotStateStore(url: url)
        XCTAssertEqual(try store.promises(botID: "a").map(\.title), ["Call"])
        let link = try XCTUnwrap(try store.currentSession(botID: "a"))
        XCTAssertEqual(link.lastDeliveredMemoryRevision, 5)
        XCTAssertTrue(link.needsFullDelivery)
        try store.confirmVendor("company", botID: "a")
        XCTAssertEqual(try store.confirmedVendors(botID: "a"), ["company"])
        let moment = Date(timeIntervalSince1970: 1_000)
        try store.updatePromise("p") { $0.trigger = .once(moment) }
        XCTAssertNotNil(try store.claimPromiseFiring("p", slot: moment))
        XCTAssertEqual(try store.promise("p")?.lastSlot, moment)
        XCTAssertEqual(try store.unsettledPromiseFirings(botID: "a").count, 1)
        store.close()
    }

    func testATombstoneWinsOverAnOlderLineAndSymbolsCount() throws {
        let store = try BotStateStore(url: nil)
        try store.registerBot("a", workspaceID: "home")
        let first = try store.remember("Tea", scope: .aboutMe, botID: "a", provenance: .person)
        try store.updateMemory(first.id, text: "Coffee")
        let second = try store.remember("Tea", scope: .aboutMe, botID: "a", provenance: .person)
        try store.forgetMemory(second.id)
        try store.undoLastMemoryChange(first.id)
        XCTAssertEqual(try store.memory(first.id)?.text, "Tea")
        XCTAssertThrowsError(try store.remember("tea", scope: .aboutMe, botID: "a", provenance: .botInference)) {
            XCTAssertEqual($0 as? BotStateStoreError, .forgotten(second.id))
        }
        XCTAssertNotEqual(BotMemoryText.normalizedKey("$100"), BotMemoryText.normalizedKey("€100"))
        XCTAssertNotEqual(BotMemoryText.normalizedKey("C++"), BotMemoryText.normalizedKey("C"))
        XCTAssertEqual(BotMemoryText.normalizedKey("Hello, World!"), BotMemoryText.normalizedKey("hello world"))
    }

    func testWorkingFolderNamesWorkOnEverySystemAndDoNotShareAPathKey() throws {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(BotFolderNames.sanitized("a/b:c*d?\"e<f>g|h\\i"), "a b c d  e f g h i")
        XCTAssertEqual(BotFolderNames.sanitized("Trip plans. . "), "Trip plans")
        XCTAssertEqual(BotFolderNames.sanitized("..."), "Bot")
        XCTAssertEqual(BotFolderNames.sanitized("con"), "Bot con")
        XCTAssertEqual(BotFolderNames.sanitized("CON .txt"), "Bot CON .txt")
        XCTAssertEqual(BotFolderNames.sanitized("NUL.jpg"), "Bot NUL.jpg")
        XCTAssertEqual(BotFolderNames.sanitized("CONIN$"), "Bot CONIN$")
        XCTAssertEqual(BotFolderNames.sanitized("COM\u{B9}"), "Bot COM\u{B9}")
        XCTAssertEqual(BotFolderNames.sanitized(". .hello. ."), "hello")
        XCTAssertEqual(BotFolderNames.sanitized("a\u{0}b"), "a b")
        XCTAssertFalse(BotFolderNames.isPlainFileName("CON.png"))
        XCTAssertFalse(BotFolderNames.isPlainFileName("a\u{0}b.png"))
        XCTAssertTrue(BotFolderNames.isPlainFileName("face.png"))
        XCTAssertFalse(BotFolderNames.sanitized("A/\u{0301}B").unicodeScalars.contains("/"))
        XCTAssertFalse(BotFolderNames.sanitized(".\u{0301}hidden").unicodeScalars.first == ".")
        XCTAssertFalse(BotFolderNames.isPlainFileName("sub/\u{0301}face.png"))
        XCTAssertFalse(BotFolderNames.isPlainFileName(".\u{0301}hidden"))
        XCTAssertFalse(BotFolderNames.isPlainFileName("face.png:\u{0301}stream"))
        XCTAssertFalse(BotFolderNames.isPlainFileName("a\\\u{0301}b.png"))
        XCTAssertNotEqual(BotFolderNames.available("Watch 봇", among: ["watch 일"], createdOn: day), "Watch 봇")
        XCTAssertEqual(BotFolderNames.available("Watch", among: ["watch"], createdOn: day), "Watch 2")
        let dated = BotFolderNames.available("회사 업무", among: ["여행 계획"], createdOn: day)
        XCTAssertTrue(dated.hasPrefix("회사 업무 20"), dated)
        XCTAssertNotEqual(BotFolderNames.pathKey(dated), BotFolderNames.pathKey("여행 계획"))
        XCTAssertEqual(BotFolderNames.available("New", among: [], createdOn: day), "New")

        let parent = FileManager.default.temporaryDirectory.appending(path: "bot-folders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        let first = try BotWorkingFolders.allocate(named: "여행 계획", in: parent, date: day)
        let second = try BotWorkingFolders.allocate(named: "회사 업무", in: parent, date: day)
        XCTAssertNotEqual(BotFolderNames.pathKey(first.lastPathComponent), BotFolderNames.pathKey(second.lastPathComponent))
    }
}
