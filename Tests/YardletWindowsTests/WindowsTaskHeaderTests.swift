import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskHeaderTests: XCTestCase {
    private let site = TaskServerPort(port: 5173, processID: 412, processName: "node.exe")
    private let api = TaskServerPort(port: 8080, processID: 977, processName: "")

    func testANarrowHeaderShowsTheFirstServerThenNone() {
        XCTAssertEqual(HeaderServers.Extent.fitting(900), .all)
        XCTAssertEqual(HeaderServers.Extent.fitting(420), .all)
        XCTAssertEqual(HeaderServers.Extent.fitting(419), .first)
        XCTAssertEqual(HeaderServers.Extent.fitting(320), .first)
        XCTAssertEqual(HeaderServers.Extent.fitting(319), .none)
        XCTAssertEqual(HeaderServers.Extent.fitting(0), .none)
    }

    func testEachHeaderButtonSaysWhatPressingItDoes() {
        typealias Kind = HeaderPanelButtons.Kind
        XCTAssertEqual(Kind.allCases, [.find, .rail, .terminal, .sidePanel])
        XCTAssertEqual(Kind.allCases.map { $0.title(isOn: false) },
                       ["Find in chat", "Show session rail", "Show terminal", "Show side panel"].map { L10n.string($0) })
        XCTAssertEqual(Kind.allCases.map { $0.title(isOn: true) },
                       ["Close find", "Hide session rail", "Hide terminal", "Hide side panel"].map { L10n.string($0) })
        XCTAssertEqual(Kind.terminal.name(isOn: true), L10n.string("Terminal"))
        XCTAssertEqual(Kind.find.shortcut(isOn: false), .conversationFind)
        XCTAssertNil(Kind.find.shortcut(isOn: true))
        XCTAssertEqual(Kind.sidePanel.shortcut(isOn: true), .toggleSidePanel)
    }

    func testTheFindButtonOpensAndClosesTheSameFind() {
        let door = ConversationFindDoor()
        var presses: [String] = []
        door.open = { presses.append("open") }
        door.close = { presses.append("close") }
        var changes = 0
        door.onChange = { changes += 1 }
        door.toggle()
        door.show(isOpen: true)
        door.show(isOpen: true)
        door.toggle()
        door.show(isOpen: false)
        XCTAssertEqual(presses, ["open", "close"])
        XCTAssertEqual(changes, 2)
    }

    func testAServerIsNamedByItsAddressAndProcess() {
        XCTAssertEqual(TaskServerWords.line(site), "localhost:5173 · node.exe")
        XCTAssertEqual(TaskServerWords.line(api), "localhost:8080")
        XCTAssertNil(TaskServerWords.others(than: [site]))
        XCTAssertEqual(TaskServerWords.others(than: [site, api]), L10n.format("and %lld more", 1))
        XCTAssertEqual(TaskServerWords.help([site, api]).components(separatedBy: "\n"), [
            "localhost:5173 · node.exe (PID 412)", "localhost:8080 (PID 977)", L10n.string("Opens in this task's browser")
        ])
    }
}
