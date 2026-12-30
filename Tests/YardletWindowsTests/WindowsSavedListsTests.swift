import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsSavedListsTests: XCTestCase {
    private let first = UUID(), second = UUID()

    func testOneTasksAutomaticFixesThatCannotBeReadLeaveTheOthers() throws {
        try withDefaults { defaults in
            let store = PullRequestAutoFixStore(defaults: defaults)
            store.setChoice(.on, for: first, pullRequestURL: nil, folder: nil)
            store.setChoice(.off, for: second, pullRequestURL: nil, folder: nil)
            try change(defaults, PullRequestAutoFixStore.defaultsKey) { saved in
                saved[first.uuidString] = ["choice": "of a later version", "sentEvents": []]
            }
            XCTAssertEqual(PullRequestAutoFixStore(defaults: defaults).records.mapValues(\.choice), [second: .off])
        }
    }

    func testOneTaskThatCannotBeReadLeavesTheOthersToGoOnAfterTheLimit() throws {
        try withDefaults { defaults in
            let waits = UsageLimitAutoContinue(resetsAt: Date(timeIntervalSince1970: 1_800_000_000),
                                               providerSessionID: "one", connection: nil)
            UsageLimitAutoContinue.save([first: waits, second: waits], to: defaults)
            XCTAssertEqual(UsageLimitAutoContinue.load(from: defaults), [first: waits, second: waits])
            try change(defaults, UsageLimitAutoContinue.preferenceKey) { saved in
                saved[first.uuidString] = ["resetsAt": "soon"]
                saved["no task"] = saved[second.uuidString]
            }
            XCTAssertEqual(UsageLimitAutoContinue.load(from: defaults), [second: waits])
        }
    }

    func testAPartOfATasksPanelsThatCannotBeReadLeavesItsUnsavedFile() throws {
        try withDefaults { defaults in
            let repository = UserDefaultsTaskWorkspaceRepository(defaults: defaults)
            var snapshot = TaskWorkspaceSnapshot()
            snapshot.panels.trailingTabs = ["files"]
            snapshot.showsSessionRail = true
            snapshot.files = WorkspaceFilePreferences(selectedPath: "a.txt", drafts: [
                "a.txt": WorkspaceFileDraft(text: "new", originalText: "old", digest: "d", encoding: .utf8)
            ])
            repository.save(snapshot, for: first)
            XCTAssertEqual(repository.load(for: first), snapshot)
            let key = "Yardlet.taskWorkspace." + first.uuidString
            try change(defaults, key) { $0["panels"] = "of a later version" }
            let read = try XCTUnwrap(repository.load(for: first))
            XCTAssertEqual(read.files, snapshot.files)
            XCTAssertEqual(read.showsSessionRail, true)
            XCTAssertEqual(read.panels, TaskWorkspaceSnapshot().panels)
            try change(defaults, key) { $0["version"] = 2 }
            XCTAssertNil(repository.load(for: first))
        }
    }

    func testOneScheduleThatCannotBeReadLeavesTheOthersAndIsKeptBeside() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "schedules.json"), repository = FileScheduledTaskRepository(fileURL: file)
            let schedules = ["one", "two"].map {
                ScheduledTask(name: $0, prompt: "-", trigger: .daily([ScheduleTime(hour: 9, minute: 0)]),
                              destination: ScheduleDestination(harness: .codex))
            }
            repository.save(ScheduleSnapshot(schedules: schedules))
            let whole = try change(file) { saved in
                var map = try XCTUnwrap(saved as? [String: Any]), list = try XCTUnwrap(map["schedules"] as? [[String: Any]])
                list[0]["trigger"] = ["of a later version": 1]
                map["schedules"] = list
                return map
            }
            let read = try XCTUnwrap(repository.load())
            XCTAssertEqual(read.schedules.map(\.name), ["two"])
            XCTAssertEqual(try aside(in: folder), [whole])
            try await expectNotice(of: file)
            repository.save(read)
            StateFileWriter.shared.flush()
            XCTAssertEqual(try repository.load(), read)
            XCTAssertEqual(try aside(in: folder), [whole])
        }
    }

    func testARunOfALaterVersionLeavesItsScheduleAndTheOtherRuns() throws {
        var schedule = ScheduledTask(name: "one", prompt: "-", trigger: .daily([ScheduleTime(hour: 9, minute: 0)]),
                                     destination: ScheduleDestination(harness: .codex))
        schedule.state.runs = [1, 2].map {
            ScheduledTaskRun(at: Date(timeIntervalSince1970: 1_800_000_000 + $0), trigger: .scheduled, outcome: .started)
        }
        var map = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(schedule)) as? [String: Any])
        var state = try XCTUnwrap(map["state"] as? [String: Any]), runs = try XCTUnwrap(state["runs"] as? [[String: Any]])
        runs[0]["trigger"] = "of a later version"
        state["runs"] = runs
        map["state"] = state
        let read = try JSONDecoder().decode(ScheduledTask.self, from: JSONSerialization.data(withJSONObject: map))
        XCTAssertEqual(read.name, "one")
        XCTAssertEqual(read.state.runs, [schedule.state.runs[1]])
    }

    func testAPairedComputersScheduleThatThisVersionCannotReadStandsInTheHostsWords() throws {
        let known = ScheduledTask(name: "known", prompt: "-", trigger: .daily([ScheduleTime(hour: 9, minute: 0)]),
                                  destination: ScheduleDestination(harness: .codex))
        var one = RemoteSchedule(id: known.id.uuidString, name: "known", when: "-", enabled: true, harnessName: "Codex")
        one.definition = try JSONEncoder().encode(known)
        var other = RemoteSchedule(id: second.uuidString, name: "of a later version", when: "-", enabled: true, harnessName: "Codex")
        other.definition = Data("{}".utf8)
        let definitions = HostScheduleDefinitions()
        XCTAssertEqual(definitions.read([one, other]).map(\.id), [known.id, second])
        XCTAssertEqual(definitions.unread, [second: other])
        XCTAssertEqual(definitions.read([one]).map(\.name), ["known"])
        XCTAssertEqual(definitions.unread, [:])
    }

    func testAConversationEntryOfALaterVersionLeavesTheOthersAndWhatWasCut() async throws {
        try await withFolder { folder in
            let entries = ["one", "two", "three", "four"].map { TranscriptEntry(content: .plan($0)) }
            let file = folder.appending(path: "\(first.uuidString).json")
            func load() -> [UUID] { FileTranscriptRepository(directoryURL: folder).load(for: first).map(\.id) }
            FileTranscriptRepository(directoryURL: folder).save(Array(entries.prefix(3)), for: first)
            let whole = try change(file) { saved in
                var list = try XCTUnwrap(saved as? [[String: Any]])
                list[1]["content"] = ["of a later version": 1]
                return list
            }
            XCTAssertEqual(load(), [entries[0].id, entries[2].id])
            XCTAssertEqual(try aside(in: folder), [whole])
            let line = #"{"snapshot":\#(whole.count)}"# + "\n" + #"{"from":"\#(entries[1].id.uuidString)"}"# + "\n"
            try Data(line.utf8).write(to: folder.appending(path: "\(first.uuidString).jsonl"))
            XCTAssertEqual(load(), [entries[2].id])
            let repository = FileTranscriptRepository(directoryURL: folder)
            repository.save(repository.load(for: first) + [entries[3]], for: first)
            XCTAssertEqual(load(), [entries[2].id, entries[3].id])
            XCTAssertEqual(try Data(contentsOf: file), whole)
        }
    }

    func testDeletingAllSignInsTakesTheCopiesOfTheirListAlong() async throws {
        try await withFolder { folder in
            let vault = FileVaultRepository(directory: folder), list = folder.appending(path: "items.json")
            vault.saveItems([VaultItem(name: "one", sites: ["one.example.test"], username: "-")])
            _ = try change(list) { _ in ["of a later version"] }
            try Data("[]".utf8).write(to: folder.appending(path: "items-other.json"))
            XCTAssertEqual(vault.loadItems(), [])
            XCTAssertEqual(try aside(in: folder).count, 1)
            vault.removeAll()
            StateFileWriter.shared.flush()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), ["items-other.json"])
        }
    }

    func testOneProjectThatCannotBeReadLeavesTheOthers() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "projects.json"), repository = FileProjectRepository(fileURL: file)
            let projects = ["one", "two"].map { Project(name: $0, primaryRoot: folder.appending(path: $0)) }
            repository.save(ProjectSnapshot(projects: projects, didImportFolderPreferences: true))
            let whole = try change(file) { saved in
                var map = try XCTUnwrap(saved as? [String: Any]), list = try XCTUnwrap(map["projects"] as? [[String: Any]])
                list[1]["roots"] = "of a later version"
                map["projects"] = list
                return map
            }
            let read = try XCTUnwrap(repository.load())
            XCTAssertEqual(read.projects.map(\.name), ["one"])
            XCTAssertTrue(read.didImportFolderPreferences)
            XCTAssertEqual(try aside(in: folder), [whole])
            try Data("{}".utf8).write(to: file)
            XCTAssertEqual(try repository.load(), ProjectSnapshot())
            try Data(#"{"version": 2, "projects": []}"#.utf8).write(to: file)
            XCTAssertNil(try repository.load())
        }
    }

    func testOneDraftThatCannotBeReadLeavesTheOthers() async throws {
        try await withFolder { folder in
            let repository = FileComposerDraftRepository(directoryURL: folder)
            let snapshot = ComposerDraftSnapshot(home: HomeDraftSnapshot(text: "home"), tasks: [
                first: TaskDraftSnapshot(text: "one"), second: TaskDraftSnapshot(text: "two")
            ])
            repository.save(snapshot) { _ in }
            StateFileWriter.shared.flush()
            XCTAssertEqual(try repository.load(), snapshot)
            XCTAssertEqual(try aside(in: folder), [])
            let whole = try change(repository.fileURL) { saved in
                var map = try XCTUnwrap(saved as? [String: Any]), list = try XCTUnwrap(map["tasks"] as? [Any])
                let place = try XCTUnwrap(list.firstIndex { $0 as? String == self.first.uuidString })
                list[place + 1] = ["text": 1]
                map["tasks"] = list
                return map
            }
            XCTAssertEqual(try repository.load(), ComposerDraftSnapshot(home: snapshot.home,
                                                                        tasks: [second: TaskDraftSnapshot(text: "two")]))
            XCTAssertEqual(try aside(in: folder), [whole])
            _ = try change(repository.fileURL) { saved in
                var map = try XCTUnwrap(saved as? [String: Any])
                map["home"] = "of a later version"
                return map
            }
            XCTAssertEqual(try repository.load().tasks, [second: TaskDraftSnapshot(text: "two")])
            XCTAssertEqual(try repository.load().home, HomeDraftSnapshot())
        }
    }

    func testOneMailAndOneSignInThatCannotBeReadLeaveTheOthers() async throws {
        try await withFolder { folder in
            let mail = folder.appending(path: MailWritingStore.fileName), account = UUID()
            let writings = ["one", "two"].map { MailWriting(composition: MailComposition(accountID: account, subject: $0)) }
            try JSONEncoder().encode(writings).write(to: mail)
            _ = try change(mail) { saved in
                var list = try XCTUnwrap(saved as? [[String: Any]])
                list[0]["composition"] = [String: Any]()
                return list
            }
            let store = MailWritingStore()
            store.restore(from: folder)
            XCTAssertEqual(store.kept, [writings[1]])
            store.stopSaving()

            let vault = FileVaultRepository(directory: folder.appending(path: "vault", directoryHint: .isDirectory))
            let items = ["one", "two"].map {
                VaultItem(name: $0, sites: ["\($0).example.test"], username: "-", createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            }
            vault.saveItems(items)
            let whole = try change(vault.directory.appending(path: "items.json")) { saved in
                var list = try XCTUnwrap(saved as? [[String: Any]])
                list[0]["policy"] = "of a later version"
                return list
            }
            XCTAssertEqual(vault.loadItems(), [items[1]])
            XCTAssertFalse(vault.isUnread)
            XCTAssertEqual(try aside(in: vault.directory), [whole])
        }
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let failures = StateFileFailures.shared
        failures.isOn = true
        defer {
            failures.isOn = false
            failures.reset()
        }
        try await body(folder)
    }

    private func change(_ file: URL, _ edit: (Any) throws -> Any) throws -> Data {
        StateFileWriter.shared.flush()
        let changed = try JSONSerialization.data(withJSONObject: edit(JSONSerialization.jsonObject(with: Data(contentsOf: file))))
        try changed.write(to: file)
        return changed
    }

    private func aside(in folder: URL) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.contains("-unreadable-") }.sorted().map { try Data(contentsOf: folder.appending(path: $0)) }
    }

    private func expectNotice(of file: URL) async throws {
        for _ in 0..<200 where StateFileFailures.shared.partlyUnreadable.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(StateFileFailures.shared.partlyUnreadable, [file])
        XCTAssertTrue(try XCTUnwrap(StateFileFailures.shared.notice).contains(file.lastPathComponent))
        XCTAssertEqual(StateFileFailures.shared.unreadable, [])
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "YardletTests.lists.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func change(_ defaults: UserDefaults, _ key: String, _ edit: (inout [String: Any]) -> Void) throws {
        let saved = try JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key)))
        var map = try XCTUnwrap(saved as? [String: Any])
        edit(&map)
        defaults.set(try JSONSerialization.data(withJSONObject: map), forKey: key)
    }
}
