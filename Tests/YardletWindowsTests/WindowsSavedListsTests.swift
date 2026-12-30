import Foundation
import XCTest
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
