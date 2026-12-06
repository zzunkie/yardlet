import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ConversationTurnWindowRenderingTests: XCTestCase {
    private let decoder = CodexTaskDecoder()

    func testATranscriptDrawsItsLatestTenTurnsAndTheRailBringsInTenMore() async throws {
        let entries = (1...90).flatMap { index in
            [TranscriptEntry(content: .user(text: "Request \(index)")),
             TranscriptEntry(content: .assistant(text: "Answer \(index)", isStreaming: false))]
        }
        let host = mount(ConversationTimeline(source: .transcript(
            entries: entries, harness: .claudeCode, status: .ready, latestTurnIsComplete: true
        )))
        defer { host.close() }
        XCTAssertEqual(drawnRequests(host).last, 90, "the latest turn is in view")
        XCTAssertEqual(drawnTurnCount(host), 10)
        XCTAssertTrue(listed(host).contains(L10n.string("Load more history")))

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Load more history")))
        await host.settle { drawnTurnCount(host) == 20 }

        for _ in 0..<7 {
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Load more history")))
            host.settle(passes: 2)
        }
        await host.settle { drawnTurnCount(host) == 90 }
        XCTAssertFalse(listed(host).contains(L10n.string("Load more history")), "every turn is drawn")
    }

    func testACodexThreadWindowsItsLoadedTurnsBeforeAskingForEarlierPages() async throws {
        var state = codexThread(turns: 81...100)
        state.thread?.turnsNextCursor = "earlier"
        let requests = Counter()
        var actions = ConversationActions()
        actions.loadMoreCodexTurns = { requests.count += 1 }
        let feed = Feed(state)
        let host = mount(FeedView(feed: feed, actions: actions))
        defer { host.close() }
        XCTAssertEqual(drawnTurnCount(host), 10)

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Load more history")))
        await host.settle { drawnTurnCount(host) == 20 }
        XCTAssertEqual(requests.count, 0, "the loaded turns come first")
        XCTAssertTrue(listed(host).contains(L10n.string("Load more history")), "the provider holds more")

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Load more history")))
        host.settle(passes: 6)
        XCTAssertEqual(requests.count, 1)
        var paged = codexThread(turns: 100)
        paged.thread?.turnsNextCursor = nil
        feed.state = paged
        host.settle(passes: 1)
        XCTAssertLessThan(drawnTurnCount(host) ?? 0, 100, "a page's turns are not all built in one display cycle")
        await host.settle { drawnTurnCount(host) == 100 }
        XCTAssertFalse(listed(host).contains(L10n.string("Load more history")), "every turn is drawn")
    }

    func testASavedCodexPlaceOutsideTheWindowWidensIt() throws {
        let position = TranscriptReadingPosition()
        position.bookmark = .init(anchorID: "turn-5", fraction: 0, followsLatest: false)
        let host = mount(ConversationTimeline(
            source: .codex(codexThread(turns: 60), workspaceURL: URL(filePath: "/tmp/yardlet"), historySelection: nil),
            readingPosition: position
        ), passes: 16)
        defer { host.close() }
        XCTAssertEqual(position.bookmark.anchorID, "turn-5")
        let shown = host.accessibilityElements(visibleOnly: true).map(\.description).joined(separator: "\n")
        XCTAssertTrue(shown.contains("Request 5"), "the saved place is in view:\n\(shown)")
        XCTAssertEqual(drawnTurnCount(host), 56, "turns 5 to 60; the ones before it stay out")
    }

    func testAHistoryResultOutsideTheWindowWidensIt() throws {
        let selection = CodexHistorySearchSelection(query: "Answer 3", snippet: nil, turnID: "turn-3", itemID: "a3")
        let host = mount(ConversationTimeline(
            source: .codex(codexThread(turns: 60), workspaceURL: URL(filePath: "/tmp/yardlet"), historySelection: selection)
        ), passes: 16)
        defer { host.close() }
        XCTAssertEqual(drawnTurnCount(host), 58, "turns 3 to 60; the ones before it stay out")
        try requireAwakeDisplay()
        let shown = host.accessibilityElements(visibleOnly: true).map(\.description).joined(separator: "\n")
        XCTAssertTrue(shown.contains("Answer 3"), "the history match is in view:\n\(shown)")
    }

    func testALongRunningTurnIsDrawnInPartsThatReadAsOneTurn() async throws {
        let assistiveReading = ConversationAssistiveReading.isOn
        ConversationAssistiveReading.isOn = { false }
        defer { ConversationAssistiveReading.isOn = assistiveReading }
        guard case var .object(running) = LongConversationFixture.streamedCodexTurn(id: "turn-2", commands: 6, seconds: 300)
        else { return XCTFail("no turn") }
        running["status"] = .string("inProgress")
        var state = codexThread(turns: 1...1)
        state.thread?.turns.append(try XCTUnwrap(decoder.turn(from: .object(running), fallbackID: "turn-2")))
        let size = NSSize(width: 720, height: 900)
        let host = WindowlessRender.Host(
            AnyView(FeedView(feed: Feed(state), actions: ConversationActions())
                .frame(width: size.width, height: size.height).background(ParityTheme.canvas)),
            size: size, appearance: .light)
        defer { host.close() }
        host.settle(passes: 10)
        let directory = try WindowlessRender.directory("conversation-rows")
        try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "running-turn-latest.png"))
        XCTAssertEqual(turnViews(host).count, ConversationTurnWindow.initialTurnCount, "the window's parts, not the whole turn")
        XCTAssertEqual(Set(gaps(host)), [ConversationLayout.itemSpacing])

        for _ in 0..<12 where listed(host).contains(L10n.string("Load more history")) {
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Load more history")))
            host.settle(passes: 2)
        }
        await host.settle { !self.listed(host).contains(L10n.string("Load more history")) }
        await host.settle {
            guard let scroll = self.conversationScrollView(host.hosting) else { return false }
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            return self.drawnRequests(host) == [1]
        }
        let gaps = gaps(host)
        XCTAssertGreaterThan(gaps.count, 20)
        XCTAssertEqual(gaps.filter { $0 == ConversationLayout.turnSpacing }.count, 1, "only between the two turns")
        XCTAssertTrue(gaps.allSatisfy { [ConversationLayout.itemSpacing, ConversationLayout.turnSpacing].contains($0) },
                      "\(gaps)")
    }

    private func turnViews(_ host: WindowlessRender.Host<AnyView>) -> [CGRect] {
        func all(_ view: NSView) -> [NSView] {
            let isTurn = view is ConversationRowCell
                || (type(of: view) == ConversationPressSurface.self && !view.subviews.isEmpty)
            return (isTurn ? [view] : []) + view.subviews.flatMap(all)
        }
        guard let scroll = conversationScrollView(host.hosting), let document = scroll.documentView else { return [] }
        let clip = scroll.contentView
        let start = clip.bounds.origin
        var frames: [ObjectIdentifier: CGRect] = [:]
        var y: CGFloat = 0
        while true {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            host.settle(passes: 1, interval: 0.01)
            for view in all(document) where view.window != nil {
                frames[ObjectIdentifier(view.subviews.first ?? view)] = view.convert(view.bounds, to: document)
            }
            let end = max(0, document.frame.height - clip.bounds.height)
            guard y < end - 0.5, clip.bounds.minY < end - 0.5 else { break }
            y = min(clip.bounds.maxY, end)
        }
        clip.scroll(to: start)
        scroll.reflectScrolledClipView(clip)
        host.settle(passes: 1, interval: 0.01)
        return frames.values
            .map { document.isFlipped ? CGRect(x: $0.minX, y: -$0.maxY, width: $0.width, height: $0.height) : $0 }
            .sorted { $0.maxY > $1.maxY }
    }

    private func conversationScrollView(_ view: NSView) -> NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        return all(view).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    private func gaps(_ host: WindowlessRender.Host<AnyView>) -> [CGFloat] {
        let frames = turnViews(host)
        return zip(frames, frames.dropFirst()).map { ($0.minY - $1.maxY).rounded() }
    }

    @Observable
    final class Feed {
        var state: CodexTaskState
        init(_ state: CodexTaskState) { self.state = state }
    }

    private struct FeedView: View {
        let feed: Feed
        let actions: ConversationActions
        var body: some View {
            ConversationTimeline(
                source: .codex(feed.state, workspaceURL: URL(filePath: "/tmp/yardlet"), historySelection: nil),
                actions: actions
            )
        }
    }

    private final class Counter { var count = 0 }

    private func mount(_ view: some View, passes: Int = 10) -> WindowlessRender.Host<AnyView> {
        let host = WindowlessRender.Host(
            AnyView(view.frame(width: 620, height: 600).background(ParityTheme.canvas)),
            size: NSSize(width: 620, height: 600)
        )
        host.settle(passes: passes)
        return host
    }

    private func listed(_ host: WindowlessRender.Host<AnyView>) -> String {
        host.accessibilityElements().map(\.description).joined(separator: "\n")
    }

    private func drawnTurnCount(_ host: WindowlessRender.Host<AnyView>) -> Int? {
        host.accessibilityElements().compactMap { element -> Int? in
            guard ConversationDrawing.isRailTurn(element.label) else { return nil }
            return element.label.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.max()
        }.max()
    }

    private func drawnRequests(_ host: WindowlessRender.Host<AnyView>) -> [Int] {
        host.accessibilityElements().compactMap { element in
            let text = element.value.isEmpty ? element.label : element.value
            guard text.hasPrefix("Request ") else { return nil }
            return Int(text.dropFirst("Request ".count))
        }
    }

    private func codexThread(turns: Int) -> CodexTaskState {
        codexThread(turns: 1...turns)
    }

    private func codexThread(turns: ClosedRange<Int>) -> CodexTaskState {
        var thread = decoder.thread(from: .object(["id": .string("thread-window")]))!
        thread.turns = turns.map { index in
            decoder.turn(from: .object([
                "id": .string("turn-\(index)"), "status": .string("completed"), "durationMs": .integer(1_000),
                "items": .array([
                    .object(["id": .string("u\(index)"), "type": .string("userMessage"),
                             "content": .array([.object(["type": .string("text"), "text": .string("Request \(index)")])])]),
                    .object(["id": .string("a\(index)"), "type": .string("agentMessage"),
                             "text": .string("Answer \(index)"), "phase": .string("final_answer")])
                ])
            ]), fallbackID: "turn-\(index)")!
        }
        return CodexTaskState(thread: thread)
    }
}
