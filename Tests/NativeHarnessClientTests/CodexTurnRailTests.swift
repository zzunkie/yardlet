import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class CodexTurnRailTests: XCTestCase {
    private let marks = (1...4).map { CodexTurnRail.Turn(id: "turn-\($0)", status: L10n.string("Completed")) }

    func testAClickAnywhereOnATurnsPlaceGoesToThatTurn() throws {
        var focused: [String] = []
        let host = makeHost(focusedTurnID: marks.last?.id) { focused.append($0) }
        defer { host.close() }
        for (index, mark) in marks.enumerated() {
            let center = try center(ofMark: index, in: host)
            for offset in [CGVector(dx: -10.5, dy: 0), CGVector(dx: 10.5, dy: 0),
                           CGVector(dx: 0, dy: 4.5), CGVector(dx: 0, dy: -4.5)] {
                try click(NSPoint(x: center.x + offset.dx, y: center.y + offset.dy), in: host)
            }
            XCTAssertEqual(focused, Array(repeating: mark.id, count: 4), "Turn \(index + 1)")
            focused.removeAll()
        }
    }

    func testAClickedRailTakesTheArrowKeysWithoutAFocusRing() throws {
        var focused: [String] = []
        let host = makeHost(focusedTurnID: marks[1].id) { focused.append($0) }
        defer { host.close() }
        try click(try center(ofMark: 1, in: host), in: host)
        try press(String(UnicodeScalar(NSDownArrowFunctionKey)!), keyCode: 125, in: host)
        XCTAssertEqual(focused, [marks[1].id, marks[2].id])
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        XCTAssertEqual(views(host.hosting).filter { String(describing: type(of: $0)).contains("FocusRing") }.count, 0,
                       "The rail draws a focus ring")
    }

    func testAMarkOverTheConversationTakesTheClick() async throws {
        let entries = LongConversationFixture.claude(turns: 4, seed: "rail-over-conversation")
        let size = NSSize(width: 700, height: 520)
        let host = WindowlessRender.Host(
            ConversationTimeline(source: .transcript(entries: entries, harness: .claudeCode, status: .ready,
                                                     latestTurnIsComplete: true))
                .frame(width: size.width, height: size.height),
            size: size, appearance: .light)
        defer { host.close() }
        host.window.alphaValue = 0
        host.window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        host.window.orderFrontRegardless()
        XCTAssertFalse(NSApplication.shared.isActive)
        host.settle(passes: 10)

        let label = L10n.format("Turn %lld of %lld", Int64(1), Int64(4))
        let point = try center(of: label, in: host)
        XCTAssertLessThan(point.x, ParityTheme.conversationInset, "the mark stands in the column's gutter")
        XCTAssertFalse(selected(label, in: host))
        try click(point, in: host)
        try await waitUntil(message: "the click reached the rail") {
            host.settle(passes: 1, interval: 0.02)
            return selected(label, in: host)
        }
    }

    private func makeHost(focusedTurnID: String?, onFocus: @escaping (String) -> Void)
        -> WindowlessRender.Host<some View> {
        let rail = CodexTurnRail(marks: marks, focusedTurnID: focusedTurnID, onFocus: onFocus,
                                 hasMoreTurns: false, onLoadMore: {})
            .frame(height: 160)
            .background(ParityTheme.canvas)
        let host = WindowlessRender.Host(rail, size: NSSize(width: 24, height: 160), appearance: .light)
        host.window.alphaValue = 0
        host.window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        host.window.orderFrontRegardless()
        XCTAssertFalse(NSApplication.shared.isActive)
        host.settle(passes: 10)
        return host
    }

    private func center(ofMark index: Int, in host: WindowlessRender.Host<some View>) throws -> NSPoint {
        try center(of: L10n.format("Turn %lld of %lld", Int64(index + 1), Int64(marks.count)), in: host)
    }

    private func center(of label: String, in host: WindowlessRender.Host<some View>) throws -> NSPoint {
        let frame = try XCTUnwrap(element(label, in: host)?.accessibilityFrame?(), label)
        return NSPoint(x: frame.midX - host.window.frame.minX, y: frame.midY - host.window.frame.minY)
    }

    private func selected(_ label: String, in host: WindowlessRender.Host<some View>) -> Bool {
        WindowlessRender.withAccessibilityTree {
            element(label, in: host)?.isAccessibilitySelected?() ?? false
        }
    }

    private func element(_ label: String, in host: WindowlessRender.Host<some View>) -> AnyObject? {
        host.hosting.layoutSubtreeIfNeeded()
        return WindowlessRender.withAccessibilityTree { () -> AnyObject? in
            func visit(_ node: AnyObject) -> AnyObject? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label { return child }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            return visit(host.hosting)
        }
    }

    private func click(_ point: NSPoint, in host: WindowlessRender.Host<some View>) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1))
            host.window.sendEvent(event)
            host.settle(passes: 3, interval: 0.02)
        }
    }

    private func press(_ characters: String, keyCode: UInt16, in host: WindowlessRender.Host<some View>) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: host.window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        host.window.sendEvent(event)
        host.settle(passes: 4)
    }
}
