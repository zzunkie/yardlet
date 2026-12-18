import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

final class TaskWorkspaceLayoutTests: XCTestCase {
    func testExpandedSidePanelKeepsTheChatOffscreenWithoutChangingTerminalHeight() {
        let layout = TaskWorkspaceMetrics.resolve(size: CGSize(width: 1000, height: 700), trailing: true, terminal: true, preferredWidth: 420, preferredHeight: 240, expanded: true)
        XCTAssertFalse(layout.showsChat)
        XCTAssertEqual(layout.chatWidth, 0)
        XCTAssertEqual(layout.trailingWidth, 1000)
        XCTAssertEqual(layout.terminalHeight, 240)
    }

    func testCompactPanelFloatsAsASheetAndFitsTerminalWithinBounds() {
        let layout = TaskWorkspaceMetrics.resolve(size: CGSize(width: 519, height: 510), trailing: true, terminal: true, preferredWidth: 900, preferredHeight: 900)
        XCTAssertEqual(layout.panelPlacement, .sheet)
        XCTAssertTrue(layout.showsChat)
        XCTAssertEqual(layout.chatWidth, 519)
        XCTAssertEqual(layout.panelInset, 8)
        XCTAssertEqual(layout.trailingWidth, 519 - 48 - 8)
        XCTAssertEqual(layout.conversationCover, 0)
        XCTAssertEqual(layout.railWidth, 0)
        XCTAssertEqual(layout.upperHeight + layout.terminalHeight + 6, 510)
        XCTAssertGreaterThanOrEqual(layout.upperHeight, 180)
    }

    func testThePanelLeavesTheConversationItsMinimumOrFloatsOverItsEdge() {
        func layout(_ width: CGFloat, preferred: CGFloat = 420) -> TaskWorkspaceMetrics {
            TaskWorkspaceMetrics.resolve(size: CGSize(width: width, height: 700), trailing: true, terminal: false,
                                         preferredWidth: preferred, preferredHeight: 240)
        }
        let wide = layout(1000, preferred: 900)
        XCTAssertEqual(wide.panelPlacement, .beside)
        XCTAssertEqual(wide.chatWidth, 560)
        XCTAssertEqual(wide.trailingWidth, 434)
        XCTAssertEqual(layout(1000, preferred: 100).trailingWidth, 320)
        XCTAssertEqual(layout(886).panelPlacement, .beside)
        let floating = layout(885)
        XCTAssertEqual(floating.panelPlacement, .over)
        XCTAssertEqual(floating.trailingWidth, 320)
        XCTAssertEqual(floating.panelInset, 8)
        XCTAssertEqual(floating.chatWidth, 560, "the conversation runs up to the floating panel")
        XCTAssertEqual(floating.conversationCover, 3)
        let under = layout(760)
        XCTAssertEqual(under.chatWidth, 560, "and keeps its minimum under the panel's edge")
        XCTAssertEqual(under.conversationCover, 128)
        XCTAssertEqual(layout(678).panelPlacement, .over)
        XCTAssertEqual(layout(677).panelPlacement, .sheet)
        XCTAssertTrue(layout(677).showsChat)
        let expanded = TaskWorkspaceMetrics.resolve(size: CGSize(width: 677, height: 700), trailing: true, terminal: false,
                                                    preferredWidth: 420, preferredHeight: 240, expanded: true)
        XCTAssertEqual(expanded.panelPlacement, .inPlace)
        XCTAssertFalse(expanded.showsChat)
        XCTAssertEqual(expanded.panelInset, 0)
        let closed = TaskWorkspaceMetrics.resolve(size: CGSize(width: 1000, height: 700), trailing: false, terminal: false, preferredWidth: 674, preferredHeight: 240)
        XCTAssertEqual(closed.chatWidth, 1000)
        XCTAssertEqual(closed.upperHeight, 700)
    }

    func testTallTerminalRetainsReadingRoomForReviewAndConversationAtEachInterfaceSize() {
        for scale in [0.94, 1.0, 1.08] {
            for trailing in [false, true] {
                let layout = TaskWorkspaceMetrics.resolve(
                    size: CGSize(width: 659, height: 650), trailing: trailing, terminal: true,
                    preferredWidth: 420, preferredHeight: 1000, interfaceScale: scale
                )
                XCTAssertEqual(layout.upperHeight, (trailing ? 320 : 280) * scale, accuracy: 0.001)
                XCTAssertGreaterThanOrEqual(layout.terminalHeight, 180)
                XCTAssertEqual(layout.upperHeight + layout.terminalHeight + 6, 650, accuracy: 0.001)
            }
        }
    }

    func testCompactExpandedPanelAndResizeUseTheSameHeightLimit() {
        let height: CGFloat = 538
        let resized = TaskWorkspaceMetrics.constrainedTerminalHeight(
            900, availableHeight: height, trailing: true, interfaceScale: 1.08
        )
        let layout = TaskWorkspaceMetrics.resolve(
            size: CGSize(width: 519, height: height), trailing: true, terminal: true,
            preferredWidth: 420, preferredHeight: resized, expanded: true, interfaceScale: 1.08
        )
        XCTAssertFalse(layout.showsChat)
        XCTAssertEqual(layout.terminalHeight, resized)
        XCTAssertEqual(layout.upperHeight, 345.6, accuracy: 0.001)
        let reduced = TaskWorkspaceMetrics.constrainedTerminalHeight(
            resized - 30, availableHeight: height, trailing: true, interfaceScale: 1.08
        )
        XCTAssertEqual(reduced, 160, "the Codex app's bottom panel keeps 160")
    }

    func testSmallHeightTransitionAndClosingTerminalStayWithinAvailableBounds() {
        for height: CGFloat in [100, 300, 400, 538] {
            let layout = TaskWorkspaceMetrics.resolve(
                size: CGSize(width: 519, height: height), trailing: true, terminal: true,
                preferredWidth: 420, preferredHeight: 1000, interfaceScale: 1.08
            )
            XCTAssertGreaterThanOrEqual(layout.upperHeight, 0)
            XCTAssertGreaterThanOrEqual(layout.terminalHeight, 0)
            XCTAssertEqual(layout.upperHeight + layout.terminalHeight + 6, height, accuracy: 0.001)
            let closed = TaskWorkspaceMetrics.resolve(
                size: CGSize(width: 519, height: height), trailing: true, terminal: false,
                preferredWidth: 420, preferredHeight: 1000, interfaceScale: 1.08
            )
            XCTAssertEqual(closed.upperHeight, height)
            XCTAssertEqual(closed.terminalHeight, 0)
        }
    }

    @MainActor
    func testTheHiddenConversationKeepsTheWidthItShowedAt() async throws {
        let turns = Int(ProcessInfo.processInfo.environment["NHC_HIDDEN_CONVERSATION_TURNS"] ?? "") ?? 40
        let restoreScrollers = WindowlessRender.overlayScrollers()
        defer { restoreScrollers() }
        let area = HiddenConversationArea()
        let conversation = ConversationTimeline(
            source: .transcript(entries: LongConversationFixture.claude(turns: turns, seed: "hidden-conversation"),
                                harness: .claudeCode, status: .ready, latestTurnIsComplete: true),
            readingPosition: TranscriptReadingPosition(), actions: ConversationActions(),
            renderState: ConversationRenderState())
        let host = WindowlessRender.Host(HiddenConversationWorkspace(area: area, conversation: conversation),
                                         size: NSSize(width: 1200, height: 800))
        defer { host.close(); ViewBodyCensus.isEnabled = false; ViewBodyCensus.reset() }
        await host.settle(until: {
            (BlankFrameProbe.conversationScrollView(in: host.hosting)?.documentView?.bounds.height ?? 0) > 800
        })
        func proseLayouts() -> Int {
            TranscriptProseRenderingTests.containers(in: host.hosting).reduce(0) { $0 + $1.newWidthLayouts }
        }
        ViewBodyCensus.isEnabled = true
        func settled() async {
            var quiet = 0, last = (-1, -1)
            await host.settle(until: {
                let now = (ViewBodyCensus[.conversationRowLaidOut], proseLayouts())
                quiet = now == last ? quiet + 1 : 0
                last = now
                return quiet >= 5
            })
        }
        await settled()
        let proseBefore = proseLayouts()
        ViewBodyCensus.reset()
        var milliseconds: [Int] = []
        func step(_ change: () -> Void) {
            var start = timespec(), end = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start)
            change()
            host.settle(passes: 4, interval: 0.01)
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &end)
            milliseconds.append((end.tv_sec - start.tv_sec) * 1_000 + (end.tv_nsec - start.tv_nsec) / 1_000_000)
        }
        for _ in 0..<3 {
            step { area.preferences.isExpanded = true }
            step { area.preferences.isExpanded = false }
        }
        step { host.window.setContentSize(NSSize(width: 600, height: 800)) }
        step { host.window.setContentSize(NSSize(width: 1200, height: 800)) }
        await settled()
        let prose = proseLayouts() - proseBefore
        let measured = ViewBodyCensus[.conversationRowLaidOut], drawn = ViewBodyCensus[.conversationTurn]
        print("[hidden-conversation] turns=\(turns) proseLayouts=\(prose) turnsMeasured=\(measured) turnsDrawn=\(drawn) "
              + "mainCPUMilliseconds=\(milliseconds)")
        XCTAssertEqual(prose, 0)
        XCTAssertLessThanOrEqual(measured, drawn)
    }

    @MainActor
    func testTheConversationAndItsComposerShareOneColumn() throws {
        XCTAssertEqual(ParityTheme.conversationColumnWidth(in: 1_100), 704)
        XCTAssertEqual(ParityTheme.conversationColumnWidth(in: 816), 704)
        XCTAssertEqual(ParityTheme.conversationColumnWidth(in: 790), 704)
        XCTAssertEqual(ParityTheme.conversationColumnWidth(in: 600), 536)
        XCTAssertEqual(ParityTheme.conversationColumnWidth(in: 50), 0)

        let exchange = [
            TranscriptEntry(content: .user(text: "Make the parser accept trailing commas.")),
            TranscriptEntry(content: .assistant(text: "Done.\n\n```swift\nlet values = [1, 2, 3,]\n```", isStreaming: false)),
            TranscriptEntry(content: .user(text: "Thanks.")),
            TranscriptEntry(content: .assistant(text: "You're welcome.", isStreaming: false))
        ]
        let entries = Array(repeating: exchange, count: 8).flatMap { $0 }
        let conversationHeight: CGFloat = 520
        let directory = try WindowlessRender.directory("conversation-column")
        for style in [NSScroller.Style.legacy, .overlay] {
            let restoreScrollers = WindowlessRender.scrollers(style)
            defer { restoreScrollers() }
            for appearance in WindowlessRender.Appearance.allCases {
                for (width, cover) in [(1_100.0, 0.0), (790.0, 0.0), (600.0, 0.0), (620.0, 180.0)] {
                    let draft = TaskComposerDraft()
                    draft.text = "Also cover nested arrays"
                    let size = NSSize(width: width, height: conversationHeight + 160)
                    let host = WindowlessRender.Host(
                        VStack(spacing: 0) {
                            ConversationTimeline(source: .transcript(entries: entries, harness: .claudeCode, status: .ready,
                                                                     latestTurnIsComplete: true))
                                .frame(height: conversationHeight)
                            PromptComposer(harness: .claudeCode, composerDraft: draft, isRunning: false).clearOfFloatingPanel()
                            Spacer(minLength: 0)
                        }
                        .environment(\.conversationTrailingCover, cover)
                        .environment(\.colorScheme, appearance.colorScheme)
                        .background(ParityTheme.canvas)
                        .frame(width: size.width, height: size.height),
                        size: size, appearance: appearance
                    )
                    defer { host.close() }
                    Self.settle(host, scrollers: style)
                    let name = "\(style == .legacy ? "legacy" : "overlay")-\(Int(width))-\(appearance.suffix)"
                    let scroll = try XCTUnwrap(Self.scrollViews(in: host.hosting).max {
                        ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
                    }, name)
                    XCTAssertGreaterThan(scroll.documentView?.frame.height ?? 0, conversationHeight, name)
                    XCTAssertEqual(scroll.scrollerStyle, style, name)
                    if style == .legacy {
                        XCTAssertGreaterThan(scroll.bounds.width - scroll.contentView.bounds.width, 10, name)
                    }
                    let capture = try host.capture()
                    try WindowlessRender.writePNG(capture.bitmap, to: directory.appending(path: "\(name).png"))
                    let edges = Self.columnEdges(capture, below: 26, before: width - 20)
                    let turns = try XCTUnwrap(edges(stride(from: 12, through: conversationHeight - 12, by: 1)), name)
                    let composer = try XCTUnwrap(edges(stride(from: conversationHeight + 40, through: conversationHeight + 40, by: 1)),
                                                 name)
                    let column = ParityTheme.conversationColumnWidth(in: width)
                    let leading = ((width - column) / 2).rounded(.down)
                    let clear = ParityTheme.conversationColumnWidth(in: width - cover)
                    XCTAssertEqual(turns.0, leading, accuracy: 0.5, "turns' leading edge, \(name)")
                    if cover == 0 {
                        XCTAssertEqual(turns.1, leading + column, accuracy: 0.5, "turns' trailing edge, \(name)")
                    }
                    guard appearance == .dark else { continue }
                    XCTAssertEqual(composer.0, leading, accuracy: 0.5, "composer's leading edge, \(name)")
                    if cover == 0 {
                        XCTAssertEqual(composer.1, leading + column, accuracy: 0.5, "composer's trailing edge, \(name)")
                    } else {
                        XCTAssertEqual(composer.1, leading + clear, accuracy: 0.5, "the composer stops at the panel, \(name)")
                    }
                }
            }
        }
    }

    @MainActor
    func testAConversationScrollViewCentersItsColumnPastALegacyScroller() throws {
        let restoreScrollers = WindowlessRender.scrollers(.legacy)
        defer { restoreScrollers() }
        for width in [1_100.0, 790.0, 600.0] {
            let size = NSSize(width: width, height: 400)
            let host = WindowlessRender.Host(
                VStack(spacing: 0) {
                    ConversationScrollView {
                        VStack(spacing: 8) {
                            ForEach(0..<40, id: \.self) { _ in Color.red.frame(height: 20) }
                        }
                        .conversationColumn()
                    }
                    .frame(height: 300)
                    Color.blue.frame(height: 40).conversationColumn()
                    Spacer(minLength: 0)
                }
                .background(Color.black)
                .frame(width: size.width, height: size.height),
                size: size
            )
            defer { host.close() }
            Self.settle(host, scrollers: .legacy)
            let scroll = try XCTUnwrap(Self.scrollViews(in: host.hosting).first, "\(width)")
            XCTAssertGreaterThan(scroll.bounds.width - scroll.contentView.bounds.width, 10, "\(width)")
            let capture = try host.capture()
            func span(_ y: CGFloat, _ matches: (NSColor) -> Bool) -> (CGFloat, CGFloat)? {
                let bitmap = capture.bitmap, scale = capture.backingScaleFactor
                let xs = (0..<bitmap.pixelsWide).filter { x in
                    bitmap.colorAt(x: x, y: Int(y * scale))?.usingColorSpace(.deviceRGB).map(matches) ?? false
                }
                guard let first = xs.first, let last = xs.last else { return nil }
                return (CGFloat(first) / scale, CGFloat(last + 1) / scale)
            }
            let rows = try XCTUnwrap(span(10) { $0.redComponent > 0.6 && $0.blueComponent < 0.5 }, "\(width)")
            let column = try XCTUnwrap(span(320) { $0.blueComponent > 0.6 && $0.redComponent < 0.5 }, "\(width)")
            XCTAssertEqual(rows.0, column.0, accuracy: 0.5, "leading edge at \(width)")
            XCTAssertEqual(rows.1, column.1, accuracy: 0.5, "trailing edge at \(width)")
        }
    }

    @MainActor
    private static func settle<Content: View>(_ host: WindowlessRender.Host<Content>, scrollers style: NSScroller.Style) {
        host.settle(passes: 2)
        for scroll in scrollViews(in: host.hosting) { scroll.scrollerStyle = style }
        host.settle(passes: 10)
    }

    @MainActor
    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }

    private static func columnEdges(_ capture: WindowlessRender.Capture, below start: CGFloat, before end: CGFloat)
        -> (StrideThrough<CGFloat>) -> (CGFloat, CGFloat)? {
        let bitmap = capture.bitmap
        let scale = capture.backingScaleFactor
        let canvas = bitmap.colorAt(x: bitmap.pixelsWide - 2, y: 2)?.usingColorSpace(.deviceRGB)
        func drawn(_ x: Int, _ y: Int) -> Bool {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let base = canvas else { return false }
            return abs(color.redComponent - base.redComponent) + abs(color.greenComponent - base.greenComponent)
                + abs(color.blueComponent - base.blueComponent) > 0.12
        }
        return { rows in
            var left = Int.max, right = Int.min
            for row in rows {
                let y = Int(row * scale)
                for x in Int(start * scale)..<Int(end * scale) where drawn(x, y) {
                    left = min(left, x)
                    right = max(right, x)
                }
            }
            return left <= right ? (CGFloat(left) / scale, CGFloat(right + 1) / scale) : nil
        }
    }
}

@MainActor @Observable
private final class HiddenConversationArea {
    var preferences = TaskWorkspacePreferences()
}

private struct HiddenConversationWorkspace: View {
    @Bindable var area: HiddenConversationArea
    let conversation: ConversationTimeline

    var body: some View {
        TaskWorkspaceLayout(showsTrailing: true, showsTerminal: false, preferences: $area.preferences,
                            onReturnToChat: {}, chat: { conversation }, rail: { EmptyView() },
                            trailing: { Color.gray }, bottom: { EmptyView() })
    }
}
