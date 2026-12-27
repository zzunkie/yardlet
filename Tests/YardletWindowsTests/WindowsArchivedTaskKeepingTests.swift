import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsArchivedTaskKeepingTests: XCTestCase {
    private let task = Foundation.UUID()

    func testWaitingMessagesComeBackHeldAfterUnarchive() {
        let repository = KeptQueues()
        let store = FollowUpQueueStore(repository: repository)
        let sent = item("보낸 말")
        store.append(sent, to: task)
        store.append(item("기다리는 말"), to: task)
        store.markSent(sent.id, messageID: "m-1", first: true, in: task)
        store.setAside(task)
        XCTAssertTrue(store.queue(for: task).isEmpty)

        let restarted = FollowUpQueueStore(repository: repository)
        restarted.takeBack(task)
        XCTAssertEqual(restarted.queue(for: task).map(\.draft.text), ["보낸 말", "기다리는 말"])
        XCTAssertTrue(restarted.queue(for: task).allSatisfy { $0.state == .pending && !$0.waitsToBeSteered })
        XCTAssertTrue(restarted.isPaused(task))
    }

    func testMessagesOfOtherTasksAreNotKept() {
        let repository = KeptQueues()
        let store = FollowUpQueueStore(repository: repository)
        store.append(item(TaskMessage(senderID: Foundation.UUID().uuidString, senderName: "Child", body: "Done").text(in: .yardlet)),
                     to: task)
        store.setAside(task)
        store.takeBack(task)
        XCTAssertTrue(store.queue(for: task).isEmpty)
        XCTAssertFalse(store.isPaused(task))
    }

    func testTheMessageOfAChildThatNeverStartedIsKeptWithItsReason() throws {
        let repository = KeptQueues()
        let store = FollowUpQueueStore(repository: repository)
        let first = TaskMessage(senderID: Foundation.UUID().uuidString, senderName: "Parent", body: "Count the files")
            .text(in: .yardlet)
        store.append(QueuedFollowUp(draft: CodexComposerDraft(first), state: .failed, failureMessage: "Stopped",
                                    unstartedEntryID: Foundation.UUID()), to: task)
        store.setAside(task)
        XCTAssertTrue(store.queue(for: task).isEmpty)

        let restarted = FollowUpQueueStore(repository: repository)
        restarted.takeBack(task)
        let kept = try XCTUnwrap(restarted.queue(for: task).first)
        XCTAssertEqual(kept.draft.text, first)
        XCTAssertEqual([kept.state == .failed, kept.isListedInComposer], [true, true])
        XCTAssertEqual(kept.failureMessage, "Stopped")
        XCTAssertFalse(restarted.isPaused(task))
    }

    func testOnlyAWorkspaceWithUnsavedEditsIsKept() {
        let repository = InMemoryTaskWorkspaceRepository()
        let store = TaskWorkspaceStore(repository: repository)
        let plain = Foundation.UUID()
        store.state(for: plain).files.preferences.query = "main"
        store.state(for: task).files.preferences.drafts = [
            "a.txt": .init(text: "새 글", originalText: "옛 글", digest: "0", encoding: .utf8)
        ]
        store.setAside(plain)
        store.setAside(task)
        XCTAssertNil(repository.load(for: plain))
        XCTAssertNil(store.loadedState(for: task))
        XCTAssertEqual(store.state(for: task).files.preferences.drafts?["a.txt"]?.text, "새 글")
        store.remove(for: task)
        XCTAssertNil(repository.load(for: task))
    }

    private func item(_ text: String) -> QueuedFollowUp {
        QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text(text)]))
    }
}

private final class KeptQueues: CodexQueueRepository {
    private var queues: [Foundation.UUID: [QueuedFollowUp]] = [:]
    private var paused = Set<Foundation.UUID>()

    func load(for sessionID: Foundation.UUID) -> [QueuedFollowUp] { queues[sessionID] ?? [] }
    func save(_ queue: [QueuedFollowUp], for sessionID: Foundation.UUID) { queues[sessionID] = queue }
    func remove(for sessionID: Foundation.UUID) {
        queues[sessionID] = nil
        paused.remove(sessionID)
    }
    func isPaused(for sessionID: Foundation.UUID) -> Bool { paused.contains(sessionID) }
    func setPaused(_ isPaused: Bool, for sessionID: Foundation.UUID) {
        if isPaused { paused.insert(sessionID) } else { paused.remove(sessionID) }
    }
    func loadShellDeliveries(for sessionID: Foundation.UUID) -> [ClaudeShellDelivery] { [] }
    func saveShellDeliveries(_ deliveries: [ClaudeShellDelivery], for sessionID: Foundation.UUID) {}
}
