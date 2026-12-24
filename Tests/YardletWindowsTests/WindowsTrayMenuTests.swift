import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsTrayMenuTests: XCTestCase {
    func testFollowsTheMenuBarProjectionAndEndsWithItsCommands() {
        let local = Foundation.UUID()
        let remote = RemoteTaskReveal(hostID: "host", taskID: Foundation.UUID().uuidString)
        let hidden = Foundation.UUID()
        var menu = MenuBarMenu(sections: [
            MenuBarMenu.Section(
                kind: .running,
                rows: [MenuBarMenu.TaskRow(sessionID: local, title: "Fix the build", subtitle: "app"),
                       MenuBarMenu.TaskRow(sessionID: Foundation.UUID(), title: "Review", subtitle: "Mac · site", remoteTask: remote)],
                more: [MenuBarMenu.TaskRow(sessionID: hidden, title: "Later", subtitle: "")]),
        ])
        menu.usage = [MenuBarMenu.UsageAccount(harness: .codex, line: "me@example.com", help: "", detail: "5h 80% left")]

        let entries = WindowsTrayMenu.entries(for: menu)

        XCTAssertEqual(entries, [
            .label(MenuBarMenu.SectionKind.running.title),
            .command("Fix the build\tapp", .openTask(local)),
            .command("Review\tMac · site", .openRemoteTask(remote)),
            .submenu(L10n.string("More"), [.command("Later", .openTask(hidden))]),
            .separator,
            .label(L10n.string("Usage")),
            .label("me@example.com\t5h 80% left"),
            .separator,
            .command(L10n.string("New task"), .newTask),
            .separator,
            .command(L10n.format("Open %@", YardletProduct.name), .openApp),
            .separator,
            .command(L10n.format("Quit %@", YardletProduct.name), .quit),
        ])
        XCTAssertEqual(WindowsTrayMenu.entries(for: .empty).first, .command(L10n.string("New task"), .newTask))
    }

    func testADownloadedUpdateIsOfferedAboveQuit() {
        var menu = MenuBarMenu.empty
        menu.update = .ready(build: "1.1.0")
        let quit = WindowsTrayMenu.Entry.command(L10n.format("Quit %@", YardletProduct.name), .quit)
        XCTAssertEqual(Array(WindowsTrayMenu.entries(for: menu).suffix(2)),
                       [.command(L10n.string("Restart to update"), .installUpdate), quit])
        menu.update = .waiting
        XCTAssertEqual(Array(WindowsTrayMenu.entries(for: menu).suffix(2)), [.label(L10n.string("Waiting to Update")), quit])
    }

    func testTheScreenBeingKeptOnIsSaidFirstWithAWayToTurnItOff() {
        var menu = MenuBarMenu.empty
        menu.keepsScreenAwake = true
        XCTAssertEqual(Array(WindowsTrayMenu.entries(for: menu).prefix(3)), [
            .label(L10n.string("Keeping the screen unlocked")), .command(L10n.string("Turn Off"), .letScreenLock), .separator
        ])
        menu.keepsScreenAwake = false
        menu.screenAwakePausedForBattery = true
        XCTAssertEqual(WindowsTrayMenu.entries(for: menu).first,
                       .label(L10n.string("Not keeping the screen unlocked: battery under 20%")))
    }

    @MainActor
    func testAWindowThatOpensOutOfSightIsNotSeenFromTheStart() throws {
        let window = try XCTUnwrap("STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, 0, 0, 0, 10, 10, nil, nil, nil, nil)
        })
        defer { DestroyWindow(window) }
        var seen: [Bool] = []
        _ = WindowsCloseToTray(window: window, answer: { .close }, onHide: {}, onSeen: { seen.append($0) }, onSessionEnd: {})
        XCTAssertEqual(seen, [false])
    }
}
