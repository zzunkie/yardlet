import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ConversationScrollOverCodeBlockTests: XCTestCase {
    private var outerScroll: NSScrollView?

    func testScrollingOverACodeBlockScrollsTheConversation() throws {
        var entries = LongConversationFixture.claude(turns: 8, seed: "scroll-over-code", links: true)
        let columns = 1...10
        let table = "| " + columns.map { "Column \($0)" }.joined(separator: " | ") + " |\n|"
            + String(repeating: "---|", count: columns.count) + "\n"
            + (1...3).map { row in "| " + columns.map { "a value wide enough to scroll, \(row).\($0)" }.joined(separator: " | ") + " |" }
                .joined(separator: "\n")
        let middle = try XCTUnwrap(entries.indices.filter {
            if case .user = entries[$0].content { return true } else { return false }
        }.dropFirst(4).first)
        entries.insert(contentsOf: [
            TranscriptEntry(content: .user(text: "Compare the cases in one table")),
            TranscriptEntry(content: .assistant(text: "Here they are.\n\n" + table, isStreaming: false))
        ], at: middle)
        let host = WindowlessRender.Host(
            ConversationTimeline(
                source: .transcript(entries: entries, harness: .claudeCode, status: .ready, latestTurnIsComplete: true)
            )
            .frame(width: 900, height: 700),
            size: NSSize(width: 900, height: 700), titled: true)
        defer { host.window.close() }
        host.window.alphaValue = 0
        host.window.ignoresMouseEvents = true
        host.window.collectionBehavior.formUnion([.transient, .ignoresCycle])
        let screens = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        host.window.setFrameOrigin(NSPoint(x: screens.minX - 5_000, y: screens.minY - 5_000))
        host.window.orderFrontRegardless()
        QABackground.moveOffScreen(host.window)
        var outer: NSScrollView?
        host.settle {
            outer = Self.scrollViews(in: host.hosting).max {
                ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
            }
            return (outer?.documentView?.frame.height ?? 0) > 2 * 700
        }
        let conversation = try XCTUnwrap(outer)
        outerScroll = conversation
        let start = conversation.contentView.bounds.minY
        for phase: CGScrollPhase in [.began, .changed, .ended] {
            send(phase: phase, delta: phase == .changed ? 20 : 0, to: conversation)
            host.settle(passes: 1, interval: 0.016)
        }
        host.settle(passes: 6, interval: 0.02)
        if conversation.contentView.bounds.minY == start {
            throw XCTSkip("the window takes no scroll here (no display frames)")
        }

        host.settle(passes: 10, interval: 0.05)
        var inner: NSScrollView?
        for _ in 0..<160 {
            let visible = conversation.convert(conversation.bounds, to: nil)
            inner = Self.scrollViews(in: conversation.documentView ?? conversation).first { candidate in
                guard candidate !== conversation, candidate.window != nil else { return false }
                let frame = candidate.convert(candidate.bounds, to: nil)
                return frame.height >= 40 && frame.midY > visible.minY + 120 && frame.midY < visible.maxY - 120
            }
            if inner != nil { break }
            let clip = conversation.contentView
            guard clip.bounds.minY > 0 else { break }
            clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY - 100)))
            conversation.reflectScrolledClipView(clip)
            host.settle(passes: 3, interval: 0.03)
        }
        let target = try XCTUnwrap(inner, "a code block or table is in view")
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        XCTAssertTrue(host.hosting.hitTest(point)?.isDescendant(of: target) ?? false, "the pointer is over the code block")

        let before = conversation.contentView.bounds.minY
        send(phase: .began, delta: 0, at: point, in: host.window)
        for _ in 0..<10 {
            send(phase: .changed, delta: 20, at: point, in: host.window)
            host.settle(passes: 1, interval: 0.016)
        }
        send(phase: .ended, delta: 0, at: point, in: host.window)
        host.settle(until: { before - conversation.contentView.bounds.minY > 100 })
        XCTAssertGreaterThan(before - conversation.contentView.bounds.minY, 100,
                             "the conversation scrolled up under the pointer over a code block")
    }

    private func send(phase: CGScrollPhase, delta: Int32, at point: NSPoint, in window: NSWindow) {
        guard let wheel = Self.wheel(phase: phase, delta: delta, at: point) else { return }
        if let list = outerScroll as? ConversationRowListScrollView, !list.handsOn(wheel) { return }
        window.sendEvent(wheel)
    }

    private func send(phase: CGScrollPhase, delta: Int32, to scroll: NSScrollView) {
        let center = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        guard scroll.window != nil,
              let wheel = Self.wheel(phase: phase, delta: delta, at: center) else { return }
        scroll.scrollWheel(with: wheel)
    }

    private static func wheel(phase: CGScrollPhase, delta: Int32, at point: NSPoint) -> NSEvent? {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: delta, wheel2: 0, wheel3: 0) else { return nil }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(delta))
        let height = NSScreen.screens.first?.frame.height ?? 0
        event.location = CGPoint(x: point.x, y: height - point.y)
        return NSEvent(cgEvent: event)
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
    }
}
