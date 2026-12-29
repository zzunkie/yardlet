import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHomeCommandsTests: XCTestCase {
    func testAProgramThatHangsIsNotWaitedForAndItsLateAnswerIsKept() async throws {
        let commands = RemoteHomeCommands(), gate = AsyncStream<Void>.makeStream()
        var reads = 0
        let read: @MainActor () async -> [RemoteComposerCommand]? = {
            reads += 1
            for await _ in gate.stream { break }
            return [RemoteComposerCommand(name: "review")]
        }
        let first = await commands.commands(for: "A", atMost: 0.02, read: read)
        XCTAssertNil(first, "nothing is known yet, which isn't an empty list")
        let second = await commands.commands(for: "A", atMost: 0.02, read: read)
        XCTAssertNil(second)
        XCTAssertEqual(reads, 1, "the next question joins the one under way")
        let whole = Task { await commands.commands(for: "A", atMost: nil, read: read) }
        gate.continuation.yield()
        let late = await whole.value
        XCTAssertEqual(late?.map(\.name), ["review"])
        let kept = await commands.commands(for: "A", atMost: 0.02, read: read)
        XCTAssertEqual(kept?.map(\.name), ["review"])
        XCTAssertEqual(reads, 1)
    }

    func testOnlyTheFirstQuestionWaitsForAProgramThatHangs() async {
        let commands = RemoteHomeCommands(), gate = AsyncStream<Void>.makeStream()
        var reads = 0
        let read: @MainActor () async -> [RemoteComposerCommand]? = {
            reads += 1
            if reads > 1 { return [RemoteComposerCommand(name: "review")] }
            for await _ in gate.stream { break }
            return []
        }
        _ = await commands.commands(for: "A", atMost: 0.02, read: read)
        let asked = ContinuousClock.now
        let second = await commands.commands(for: "A", atMost: 30, read: read)
        XCTAssertNil(second)
        XCTAssertLessThan(asked.duration(to: .now), .seconds(10), "it was waited for once")
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(commands.offers("review", for: "A"))
        let later = await commands.commands(for: "A", atMost: 30, patience: 0, read: read)
        XCTAssertEqual(later?.map(\.name), ["review"], "later it is read anew")
        XCTAssertTrue(commands.offers("review", for: "A"))
        XCTAssertFalse(commands.offers("review", for: "B"))
        gate.continuation.yield()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(commands.offers("review", for: "A"), "the old read changes nothing when it ends at last")
    }

    func testAReadThatFailedIsNoAnswer() async {
        let commands = RemoteHomeCommands()
        var answer: [RemoteComposerCommand]?, reads = 0
        let read: @MainActor () async -> [RemoteComposerCommand]? = {
            reads += 1
            return answer
        }
        let failed = await commands.commands(for: "A", atMost: 5, read: read)
        XCTAssertNil(failed, "nothing is known, which isn't an empty list")
        answer = []
        let none = await commands.commands(for: "A", atMost: 5, read: read)
        XCTAssertEqual(none?.count, 0)
        XCTAssertEqual(reads, 2, "a failure is asked again at once")
        let kept = await commands.commands(for: "A", atMost: nil, read: read)
        XCTAssertEqual(kept?.count, 0)
        XCTAssertEqual(reads, 2)
    }
}
