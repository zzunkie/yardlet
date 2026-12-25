import Foundation
import XCTest
@testable import NativeHarnessClient

final class TranscriptBuilderTests: XCTestCase {
    func testTurnCompletionExpiresUnansweredPermissionWithoutChangingPriorDecisions() {
        var builder = TranscriptBuilder()
        let allowed = PermissionRequest(id: "allowed", title: "Allowed", detail: nil, command: nil)
        let pending = PermissionRequest(id: "canceled", title: "Canceled tool", detail: nil, command: nil)
        builder.apply(.permissionRequested(allowed))
        builder.resolvePermission(id: allowed.id, decision: .allow)
        builder.apply(.permissionRequested(pending))
        builder.apply(.turnCompleted)
        builder.resolvePermission(id: pending.id, decision: .allow)
        XCTAssertEqual(builder.entries.map(\.content), [
            .permission(allowed, state: .allowed), .permission(pending, state: .expired)
        ])
    }

    func testRuntimeEndExpiresPendingApprovalAndRetainsPartialResponse() {
        var builder = TranscriptBuilder()
        let allowed = PermissionRequest(id: "allowed", title: "Already allowed", detail: nil, command: nil)
        let pending = PermissionRequest(id: "pending", title: "No longer answerable", detail: nil, command: nil)
        builder.apply(.permissionRequested(allowed))
        builder.resolvePermission(id: allowed.id, decision: .allow)
        builder.apply(.permissionRequested(pending))
        builder.apply(.assistantDelta("Partial response 👩🏽‍💻"))
        builder.endRuntime()
        XCTAssertEqual(builder.entries.map(\.content), [
            .permission(allowed, state: .allowed), .permission(pending, state: .expired),
            .assistant(text: "Partial response 👩🏽‍💻", isStreaming: false)
        ])
        builder.resolvePermission(id: pending.id, decision: .allow)
        XCTAssertEqual(builder.entries[1].content, .permission(pending, state: .expired))
    }

    func testTrackedEntriesMatchAScanAfterEveryKindOfEdit() {
        var random = SystemRandomNumberGenerator()
        let seed = UInt64.random(in: .min ... .max, using: &random)
        var state = seed
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        func entry() -> TranscriptEntry {
            let id = "activity-\(next(12))"
            let content: TranscriptEntryContent = switch next(7) {
            case 0: .permission(PermissionRequest(id: id, title: "Run", detail: nil, command: nil), state: .pending)
            case 1: .permission(PermissionRequest(id: id, title: "Run", detail: nil, command: nil), state: .expired)
            case 2: .activity(HarnessActivity(id: id, kind: "Bash", title: "Build"), state: .running)
            case 3: .activity(HarnessActivity(id: id, kind: "Bash", title: "Build"), state: .completed)
            case 4: .compaction(HarnessContextCompaction(phase: .started))
            case 5: .compaction(HarnessContextCompaction(phase: .completed))
            default: .user(text: "Message")
            }
            return TranscriptEntry(content: content)
        }
        var list = TranscriptEntryList((0..<20).map { _ in entry() })
        var expected = list.elements
        for step in 0..<3_000 {
            let position = next(expected.count + 1)
            switch next(6) {
            case 0, 1:
                let added = entry()
                list.append(added)
                expected.append(added)
            case 2 where position < expected.count:
                let changed = entry()
                list[position] = changed
                expected[position] = changed
            case 3:
                let count = min(next(4), expected.count)
                list.removeFirst(count)
                expected.removeFirst(count)
            case 4 where position < expected.count:
                list.remove(at: position)
                expected.remove(at: position)
            default:
                let range = position..<min(expected.count, position + next(4))
                let added = (0..<next(5)).map { _ in entry() }
                list.replaceSubrange(range, with: added)
                expected.replaceSubrange(range, with: added)
            }
            func indices(_ matches: (TranscriptEntryContent) -> Bool) -> IndexSet {
                IndexSet(expected.indices.filter { matches(expected[$0].content) })
            }
            let place = "seed \(seed), step \(step)"
            XCTAssertEqual(list.elements, expected, place)
            XCTAssertEqual(list.pendingPermissionIndices, indices {
                if case .permission(_, .pending) = $0 { true } else { false }
            }, place)
            XCTAssertEqual(list.runningActivityIndices, indices {
                if case .activity(_, .running) = $0 { true } else { false }
            }, place)
            XCTAssertEqual(list.runningCompactionIndices, indices {
                if case let .compaction(compaction) = $0 { compaction.phase == .started } else { false }
            }, place)
            for id in (0..<12).map({ "activity-\($0)" }) {
                XCTAssertEqual(list.lastActivityIndex(of: id), expected.lastIndex { $0.activityID == id }, place)
            }
        }
        list.append(entry())
        _ = list.takeChange()
        let count = list.count
        list.removeAll()
        XCTAssertTrue(list.hasUntakenChange)
        XCTAssertEqual(list.takeChange(), TranscriptChange(dropped: count, kept: 0))
    }

    func testRestoredTranscriptClosesStreamingAndOmitsUnauthoritativeRuntimeCards() {
        let activity = HarnessActivity(
            id: "activity",
            kind: "Bash",
            title: "Build",
            detail: nil
        )
        let permission = PermissionRequest(
            id: "permission",
            title: "Run command",
            detail: nil,
            command: "swift test"
        )
        let builder = TranscriptBuilder(entries: [
            TranscriptEntry(content: .assistant(text: "partial", isStreaming: true)),
            TranscriptEntry(content: .activity(activity, state: .running)),
            TranscriptEntry(content: .permission(permission, state: .pending))
        ])

        XCTAssertEqual(
            builder.entries.map(\.content),
            [.assistant(text: "partial", isStreaming: false)]
        )
    }

    func testCoalescesAssistantDeltasAndFinalMessageWithoutDuplication() {
        var builder = TranscriptBuilder()
        builder.apply(.assistantDelta("hel"))
        builder.apply(.assistantDelta("lo"))

        XCTAssertEqual(
            builder.entries.map(\.content),
            [.assistant(text: "hello", isStreaming: true)]
        )

        builder.apply(.assistantMessageCompleted("hello"))
        XCTAssertEqual(
            builder.entries.map(\.content),
            [.assistant(text: "hello", isStreaming: false)]
        )
    }

    func testUpdatesActivityAndPermissionInPlace() {
        var builder = TranscriptBuilder()
        let activity = HarnessActivity(
            id: "tool-1",
            kind: "Bash",
            title: "Run tests",
            detail: "swift test"
        )
        let permission = PermissionRequest(
            id: "permission-1",
            title: "Run command",
            detail: nil,
            command: "swift test"
        )
        builder.apply(.activityStarted(activity))
        builder.apply(.activityCompleted(activity))
        builder.apply(.permissionRequested(permission))
        builder.resolvePermission(id: permission.id, decision: .deny)

        XCTAssertEqual(builder.entries.count, 2)
        XCTAssertEqual(builder.entries[0].content, .activity(activity, state: .completed))
        XCTAssertEqual(builder.entries[1].content, .permission(permission, state: .denied))
    }

    func testUserMessageFinishesPriorAssistantStream() {
        var builder = TranscriptBuilder()
        builder.apply(.assistantDelta("answer"))
        builder.appendUser("follow-up")

        XCTAssertEqual(builder.entries.map(\.content), [
            .assistant(text: "answer", isStreaming: false),
            .user(text: "follow-up")
        ])
    }

    func testStructuredWorkBoundaryClosesAssistantBeforeFinalMessage() {
        var builder = TranscriptBuilder()
        let activity = HarnessActivity(
            id: "tool-1",
            kind: "read",
            title: "Read file",
            detail: nil
        )
        builder.apply(.assistantDelta("Inspecting."))
        builder.apply(.activityStarted(activity))
        builder.apply(.assistantDelta("Final answer."))
        builder.apply(.turnCompleted)

        XCTAssertEqual(builder.entries.map(\.content), [
            .assistant(text: "Inspecting.", isStreaming: false),
            .activity(activity, state: .stopped),
            .assistant(text: "Final answer.", isStreaming: false)
        ])
    }

    func testTerminalEventsStopOwnedRunningActivitiesWithoutInventingSuccess() {
        let activity = HarnessActivity(
            id: "tool-1",
            kind: "list_dir",
            title: "list dir",
            detail: "permission check failed"
        )

        var completedTurn = TranscriptBuilder()
        completedTurn.apply(.activityStarted(activity))
        completedTurn.apply(.assistantDelta("I could not list that directory."))
        completedTurn.apply(.turnCompleted)
        XCTAssertEqual(completedTurn.entries.map(\.content), [
            .activity(activity, state: .stopped),
            .assistant(text: "I could not list that directory.", isStreaming: false)
        ])

        var failedTurn = TranscriptBuilder()
        failedTurn.apply(.activityStarted(activity))
        failedTurn.apply(.error(message: "Harness process exited without a terminal result", recoverable: true))
        XCTAssertEqual(failedTurn.entries.map(\.content), [
            .activity(activity, state: .stopped),
            .error(message: "Harness process exited without a terminal result", recoverable: true)
        ])

        var disconnected = TranscriptBuilder()
        disconnected.apply(.activityStarted(activity))
        disconnected.endRuntime()
        XCTAssertEqual(disconnected.entries.map(\.content), [
            .activity(activity, state: .stopped)
        ])
    }

    func testPlanUpdatesReplaceWithinATurnAndStartAfterNextUserMessage() {
        var builder = TranscriptBuilder()
        builder.appendUser("first")
        builder.apply(.planUpdated("[ ] Inspect"))
        builder.apply(.planUpdated("[x] Inspect\n[~] Implement"))

        XCTAssertEqual(builder.entries.map(\.content), [
            .user(text: "first"),
            .plan("[x] Inspect\n[~] Implement")
        ])

        builder.appendUser("next")
        builder.apply(.planUpdated("[ ] Verify"))
        XCTAssertEqual(builder.entries.map(\.content), [
            .user(text: "first"),
            .plan("[x] Inspect\n[~] Implement"),
            .user(text: "next"),
            .plan("[ ] Verify")
        ])
    }

    func testTranscriptRenderWindowBoundsLargeMarkdownWithoutMutatingSource() {
        let source = String(repeating: "a", count: TranscriptRenderWindow.chunkCharacterLimit + 7)

        let first = TranscriptRenderWindow(
            text: source,
            characterLimit: TranscriptRenderWindow.chunkCharacterLimit
        )
        XCTAssertTrue(first.hasMore)
        XCTAssertTrue(first.isWindowed)
        XCTAssertEqual(
            first.text,
            String(repeating: "a", count: TranscriptRenderWindow.chunkCharacterLimit) + "\n\n…"
        )
        XCTAssertEqual(source.count, TranscriptRenderWindow.chunkCharacterLimit + 7)

        let expanded = TranscriptRenderWindow(
            text: source,
            characterLimit: TranscriptRenderWindow.chunkCharacterLimit, showsAll: true
        )
        XCTAssertFalse(expanded.hasMore)
        XCTAssertTrue(expanded.isWindowed)
        XCTAssertEqual(expanded.text, source)
    }

    func testTranscriptRenderWindowDoesNotWindowOrdinaryResponse() {
        let window = TranscriptRenderWindow(text: "**hello**", characterLimit: 32_000)
        let reusedExpandedWindow = TranscriptRenderWindow(text: "**hello**", characterLimit: 32_000, showsAll: true)

        XCTAssertFalse(window.hasMore)
        XCTAssertFalse(window.isWindowed)
        XCTAssertEqual(window.text, "**hello**")
        XCTAssertFalse(reusedExpandedWindow.hasMore)
        XCTAssertFalse(reusedExpandedWindow.isWindowed)
        XCTAssertEqual(reusedExpandedWindow.text, "**hello**")
    }
}
