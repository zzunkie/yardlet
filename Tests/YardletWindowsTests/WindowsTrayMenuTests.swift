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

    func testTheIconGoesWithItsSettingUnlessNoWindowIsLeftToReturnTo() {
        func belongs(_ isWanted: Bool, _ isShown: Bool, _ isOnlyWayBack: Bool) -> Bool {
            WindowsTrayIcon.belongs(isWanted: isWanted, isShown: isShown, isOnlyWayBack: isOnlyWayBack)
        }
        XCTAssertTrue(belongs(true, false, false))
        XCTAssertFalse(belongs(false, true, false))
        XCTAssertTrue(belongs(false, true, true))
        XCTAssertFalse(belongs(false, false, true))
    }

    func testARowSaysATasksStateUnlessItsSectionDoes() {
        func titles(_ kind: MenuBarMenu.SectionKind, _ status: SidebarTaskStatus?) -> String? {
            let row = MenuBarMenu.TaskRow(sessionID: UUID(), title: "Fix the build", subtitle: "app", status: status)
            let menu = MenuBarMenu(sections: [MenuBarMenu.Section(kind: kind, rows: [row], more: [])])
            guard case let .command(title, _) = WindowsTrayMenu.entries(for: menu)[1] else { return nil }
            return title
        }
        XCTAssertEqual(titles(.running, .awaitingApproval), "Fix the build\t\(L10n.string("Needs approval")) · app")
        XCTAssertEqual(titles(.running, .running), "Fix the build\tapp")
        XCTAssertEqual(titles(.pinned, .running), "Fix the build\t\(L10n.string("Running")) · app")
        XCTAssertEqual(titles(.unread, .unread), "Fix the build\tapp")
        XCTAssertEqual(titles(.recent, .unread), "Fix the build\t\(L10n.string("Unread response")) · app")
        XCTAssertEqual(titles(.recent, nil), "Fix the build\tapp")
    }

    func testAnAccountsResetTimesStandUnderIt() {
        var menu = MenuBarMenu.empty
        menu.usageToday = "Today"
        menu.usage = [MenuBarMenu.UsageAccount(harness: .codex, line: "me", help: "", detail: "5h", resets: "Resets 15:40"),
                      MenuBarMenu.UsageAccount(harness: .claudeCode, line: "you", help: "")]
        XCTAssertEqual(WindowsTrayMenu.usage(menu), ["Today", "me\t5h", "\tResets 15:40", "you"])
        XCTAssertEqual(Array(WindowsTrayMenu.entries(for: menu).prefix(5)),
                       [WindowsTrayMenu.usageTitle] + WindowsTrayMenu.usage(menu).map(WindowsTrayMenu.Entry.label))
    }

    func testUsageThatComesLateGoesWhereItWouldHaveStood() throws {
        let row = MenuBarMenu.TaskRow(sessionID: UUID(), title: "Fix the build", subtitle: "app")
        let busy = MenuBarMenu(sections: [MenuBarMenu.Section(kind: .running, rows: [row], more: [])])
        for var menu in [MenuBarMenu.empty, busy] {
            var entries = WindowsTrayMenu.entries(for: menu)
            let start = try XCTUnwrap(WindowsTrayMenu.newUsageStart(in: entries))
            entries.insert(contentsOf: [WindowsTrayMenu.usageTitle, .label("Today"), .separator], at: start)
            menu.usageToday = "Today"
            XCTAssertEqual(entries, WindowsTrayMenu.entries(for: menu))
        }
    }

    func testAMenuThatGrowsKeepsTheEdgeItOpenedFromAndStaysOnTheScreen() {
        func top(_ before: ClosedRange<Int>, _ height: Int, _ y: Int) -> Int {
            WindowsTrayMenu.top(ofMenu: before, now: height, openedAt: y, screen: 0...1080)
        }
        XCTAssertEqual(top(800...1040, 300, 1040), 740)
        XCTAssertEqual(top(40...280, 300, 40), 40)
        XCTAssertEqual(top(700...1000, 500, 700), 580)
        XCTAssertEqual(top(100...1040, 1000, 1040), 40)
        XCTAssertEqual(top(100...1040, 1200, 1040), 0)
        XCTAssertEqual(WindowsTrayMenu.top(ofMenu: -900 ... -700, now: 300, openedAt: -700, screen: -1080...0), -1000)
    }

    func testADownloadedUpdateIsOfferedAboveQuit() {
        var menu = MenuBarMenu.empty
        menu.update = .ready(build: "1.1.0")
        let quit = WindowsTrayMenu.Entry.command(L10n.format("Quit %@", YardletProduct.name), .quit)
        XCTAssertEqual(Array(WindowsTrayMenu.entries(for: menu).suffix(2)),
                       [.command(L10n.string("Restart to update"), .installUpdate), quit])
        menu.update = .ready(build: "2.0.0", requiresConfirmation: true)
        XCTAssertEqual(Array(WindowsTrayMenu.entries(for: menu).suffix(2)),
                       [.command(L10n.format("Update to %@", "2.0"), .installUpdate), quit])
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
