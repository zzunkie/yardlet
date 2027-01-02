import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailListDesignRenderingTests: XCTestCase {
    private let able = MailAbilities(movesThreads: true, managesFolders: true, supportsPromotionsSplit: true,
                                     searchesByConditions: true, folderDeletion: .keepsMessages)

    override func setUp() async throws { show(true) }

    override func tearDown() async throws { show(false) }

    func testALongListDrawsOnlyTheRowsInView() async throws {
        let (center, _) = try await open(10_000)
        let window = MailWindowState()
        let host = host(center, window)
        defer { host.close() }
        let drawn = { host.accessibilityElements().filter { $0.label.hasPrefix("Sender ") }.count }
        await host.settle(until: { drawn() > 0 })
        let scroll = try XCTUnwrap(WindowlessRender.scrollViews(in: host.hosting).max { $0.frame.height < $1.frame.height })
        let clock = ContinuousClock()
        var most = drawn(), longest = Duration.zero
        for step in 1...40 {
            let started = clock.now
            scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step) * 300))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.hosting.layoutSubtreeIfNeeded()
            longest = max(longest, clock.now - started)
            host.settle(passes: 1, interval: 0.005)
            most = max(most, drawn())
        }
        XCTAssertLessThanOrEqual(most, 60, "Scrolling keeps to the rows in view")
        print("[mail list] 10,000 threads: at most \(most) rows drawn, longest step \(longest)")
    }

    func testTheKeyboardPicksAllUndoesAndLeavesTheSelection() async throws {
        let (center, transport) = try await open(6)
        let window = MailWindowState()
        let host = host(center, window)
        defer { host.close() }
        await host.settle(until: { host.accessibilityElements().contains { $0.label == "Sender 0" } })
        func take(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            try XCTUnwrap(Self.keys(in: host.hosting)).take(event(text, code, flags, host))
        }

        XCTAssertTrue(try take("a", 0, .command))
        XCTAssertEqual(window.picked(in: center).count, 6)
        let title = MailDesignSelection.title(6)
        await host.settle(until: { host.accessibilityElements().contains { $0.label == title || $0.value == title } })
        XCTAssertTrue(try take("\u{1B}", 53))
        XCTAssertFalse(window.picks.isActive)
        XCTAssertFalse(try take("z", 6, .command), "With nothing to undo the key goes on")
        XCTAssertFalse(try take("p", 35, .command), "With no mail open, so does ⌘P")
        window.select(MailThreadKey(accountID: MailFixture.work.id, threadID: "t0"), in: center)
        await host.settle(until: { window.printable != nil })
        XCTAssertTrue(try take("p", 35, .command))

        window.pickAll(in: center)
        await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Archive") } })
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Archive")))
        await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("Undo") } })
        XCTAssertTrue(window.rows(in: center).isEmpty)
        XCTAssertTrue(try take("z", 6, .command))
        await host.settle(until: { window.rows(in: center).count == 6 && !center.undo.canUndo })
        let places = await transport.place(of: "t3")
        XCTAssertEqual(places, "INBOX")
    }

    func testMailboxesTakeTheListsPlaceUntilOneIsChosen() async throws {
        let (center, _) = try await open(3)
        try await center.toggleFavorite(.folder("L1", of: MailFixture.work.id, named: "Clients"))
        let window = MailWindowState()
        let host = host(center, window)
        defer { host.close() }
        let count = { (label: String) in host.accessibilityElements().filter { $0.label == label }.count }
        await host.settle(until: { count("Sender 0") == 1 })
        let chip = try XCTUnwrap(host.frames(labelled: "Clients").first)
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("All inboxes")))
        await host.settle(until: { count("Clients") == 2 })
        XCTAssertEqual(count("Sender 0"), 0, "The mail gives its place to the mailboxes")
        XCTAssertEqual(count(L10n.string("Filter mail")), 0)
        XCTAssertEqual(host.frames(labelled: "Clients").map(\.minY).max(), chip.minY, "The favorites stay where they were")
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mailboxes")))
        await host.settle(until: { count("Sender 0") == 1 })
        window.showsFolders = true
        await host.settle(until: { count("Clients") == 2 })
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail sent")))
        await host.settle(until: { !window.showsFolders })
        XCTAssertEqual(window.mailbox, .folder(accountID: MailFixture.work.id, folderID: "SENT"))
    }

    func testADropOnAFavoriteMovesTheMailThatTheDragCarries() async throws {
        try XCTSkipUnless(UTType.yardletMailReference.conforms(to: .data),
                          "No registered app declares \(UTType.yardletMailReference.identifier), so a drop cannot be read")
        let (center, transport) = try await open(3)
        let window = MailWindowState()
        let folder = MailFavorite.folder("L1", of: MailFixture.work.id, named: "Clients")
        try await center.toggleFavorite(folder)
        let host = host(center, window)
        defer { host.close() }
        await host.settle(until: { !host.frames(labelled: "Clients").isEmpty })
        let chip = try XCTUnwrap(host.frames(labelled: "Clients").first)
        let point = NSPoint(x: chip.midX, y: chip.midY)
        var drags: [TaskRowDrag] = []
        defer { drags.forEach { $0.close() } }
        func drop(_ token: UUID) throws -> Bool {
            let drag = TaskRowDrag(Data(token.uuidString.utf8), as: .yardletMailReference, at: point, in: host.window)
            drags.append(drag)
            let target = try XCTUnwrap(drag.destination(in: host.hosting))
            _ = target.draggingEntered(drag)
            _ = target.draggingUpdated(drag)
            return target.performDragOperation(drag)
        }
        let row = try XCTUnwrap(window.rows(in: center).first)
        XCTAssertFalse(try drop(UUID()), "Nothing is being dragged in this window")
        let token = window.dragging.begin(window.carry([row], in: center))
        _ = try drop(UUID())
        try await Task.sleep(for: .milliseconds(300))
        let untouched = await transport.changes
        XCTAssertTrue(untouched.isEmpty, "Another drag's token moves nothing")
        XCTAssertNotNil(window.dragging.held, "Only its own token uses a drag up")
        XCTAssertTrue(try drop(token))
        await host.settle(until: { window.dragging.held == nil })
        try await waitUntil { await transport.place(of: row.id.threadID) == "L1" }
    }

    func testTheReleasedDesignKeepsItsListAndShowsNoneOfTheNewParts() async throws {
        show(false)
        let (center, _) = try await open(4)
        try await center.addFavorite(.person("ana@vendor.example", named: "Ana"))
        let window = MailWindowState()
        let host = host(center, window)
        defer { host.close() }
        await host.settle(until: { host.accessibilityElements().contains { $0.label == "Sender 0" } })
        await center.change([MailThreadKey(accountID: MailFixture.work.id, threadID: "t1")], .archived)
        host.settle(passes: 6)
        let labels = Set(host.accessibilityElements().map(\.label))
        XCTAssertTrue(labels.contains(L10n.string("Mailboxes")))
        for label in ["Filter mail", "Favorites", "Undo"] { XCTAssertFalse(labels.contains(L10n.string(label)), label) }
        XCTAssertFalse(labels.contains("Ana"))
        XCTAssertNil(Self.keys(in: host.hosting))
        XCTAssertFalse(MacShortcut.offered.contains(.mailUndo) || MacShortcut.offered.contains(.mailSelectAll)
            || MacShortcut.offered.contains(.mailPrint))
    }

    private func show(_ isOn: Bool) {
        NewDesign.isOn = isOn
        ThemeResolution.invalidate()
    }

    private func host(_ center: MailboxCenter, _ window: MailWindowState) -> WindowlessRender.Host<AnyView> {
        let size = NSSize(width: 900, height: 640)
        return WindowlessRender.Host(AnyView(HStack(spacing: 0) {
            MailListRail(center: center, window: window, onNewMessage: {}, onRefresh: {}).frame(width: 300)
            MailContent(center: center, window: window, actions: MailActions())
        }
        .frame(width: size.width, height: size.height)
        .environment(\._accessibilityReduceMotion, true)), size: size, appearance: .light, alpha: 0)
    }

    private func event(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags,
                       _ host: WindowlessRender.Host<AnyView>) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: host.window.windowNumber, context: nil, characters: text,
                                       charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    private static func keys(in view: NSView) -> MailDesignKeys.KeyView? {
        (view as? MailDesignKeys.KeyView) ?? view.subviews.lazy.compactMap(keys).first
    }

    private func open(_ count: Int) async throws -> (MailboxCenter, FixtureMailTransport) {
        let fixture = MailFixture()
        let threads = (0..<count).map { index in
            fixture.single(MailFixture.work.id, "t\(index)", from: MailAddress(name: "Sender \(index)", address: "s\(index)@acme.example"),
                           date: .now.addingTimeInterval(-Double(index + 1) * 120), subject: "Plan \(index)", text: "Notes")
        }
        let transport = FixtureMailTransport(account: MailFixture.work, threads: threads, labels: [("L1", "Clients")], abilities: able)
        await transport.setPageSize(max(count, 50))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailListDrawn-\(UUID().uuidString)")))
        let center = MailboxCenter(defaults: defaults, toastTimer: { _, _ in {} })
        center.setEnabled(true)
        center.setAccounts([(MailFixture.work, transport)])
        await center.refresh()
        return (center, transport)
    }
}
