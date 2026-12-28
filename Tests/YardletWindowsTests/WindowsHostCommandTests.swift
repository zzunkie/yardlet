import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostCommandTests: XCTestCase {
    @MainActor
    private final class Host {
        var asked: [String] = []
        private var waiting: [CheckedContinuation<[RemoteComposerCommand]?, Never>] = []

        func commands(_ taskID: String) async -> [RemoteComposerCommand]? {
            asked.append(taskID)
            return await withCheckedContinuation { waiting.append($0) }
        }

        func answer(_ names: [String]?) {
            waiting.removeFirst().resume(returning: names?.map { RemoteComposerCommand(name: $0, runs: true) })
        }
    }

    private let host = Host()
    private lazy var commands = RemoteTaskCommands { [host] in await host.commands($0) }
    private var changes = 0

    private func ask() -> Task<Void, Never> { Task { await commands.read() } }

    private func hostIsAsked(_ count: Int) async {
        for _ in 0..<1_000 where host.asked.count < count { await Task.yield() }
        XCTAssertEqual(host.asked.count, count)
    }

    override func setUp() async throws {
        commands.onChange = { [weak self] in self?.changes += 1 }
    }

    func testTheListStaysUntilTheHostAnswersAndChangesOnlyWithTheAnswer() async {
        commands.show("a")
        let first = ask()
        await hostIsAsked(1)
        await commands.read()
        XCTAssertEqual(host.asked.count, 1, "one read at a time")
        host.answer(["compact"])
        await first.value
        XCTAssertEqual(commands.rows.map(\.name), ["compact"])
        XCTAssertEqual(changes, 1)

        let same = ask()
        await hostIsAsked(2)
        XCTAssertEqual(commands.rows.map(\.name), ["compact"])
        host.answer(["compact"])
        await same.value
        XCTAssertEqual(changes, 1)

        let next = ask()
        await hostIsAsked(3)
        host.answer(["compact", "review"])
        await next.value
        XCTAssertEqual(commands.rows.map(\.name), ["compact", "review"])
        XCTAssertEqual(changes, 2)

        let refused = ask()
        await hostIsAsked(4)
        host.answer(nil)
        await refused.value
        XCTAssertEqual(commands.rows.map(\.name), ["compact", "review"])
        XCTAssertEqual(changes, 2)
    }

    func testAReadThatFailedIsMadeAgainWhenItWasAskedForMeanwhile() async {
        commands.show("a")
        let read = ask()
        await hostIsAsked(1)
        await commands.read()
        host.answer(nil)
        await hostIsAsked(2)
        host.answer(["review"])
        await read.value
        XCTAssertEqual(commands.rows.map(\.name), ["review"])
    }

    func testAnAnswerForTheTaskBeforeIsLeft() async {
        commands.show("a")
        let old = ask()
        await hostIsAsked(1)
        commands.show("b")
        let new = ask()
        await hostIsAsked(2)
        host.answer(["old"])
        await old.value
        XCTAssertNil(commands.listed)
        host.answer(["new"])
        await new.value
        XCTAssertEqual(commands.rows.map(\.name), ["new"])
        XCTAssertEqual(host.asked, ["a", "b"])
    }

    func testTheChosenCommandStaysChosenInANewList() {
        func command(_ name: String) -> ProviderComposerCommand {
            ProviderComposerCommand(name: name, description: "", argumentHint: "")
        }
        let matches = ["check", "compact", "review"].map(command)
        XCTAssertEqual(ComposerTypedLists.keptCommandHighlight(on: command("review"), in: matches), 2)
        XCTAssertEqual(ComposerTypedLists.keptCommandHighlight(on: command("gone"), in: matches), 0)
        XCTAssertEqual(ComposerTypedLists.keptCommandHighlight(on: nil, in: matches), 0)
    }
}
