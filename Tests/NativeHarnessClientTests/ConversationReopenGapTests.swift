import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ConversationReopenGapTests: XCTestCase {
    static let answer = (0..<5).map { _ in
        "The parser returned early on an empty input, so the lexer never saw the end token. "
            + String(repeating: "Some words that wrap across the line as an answer does. ", count: 5)
    }.joined(separator: "\n\n") + "\n\n- Fixed the early return\n- Added a test\n- Ran the suite"

    private func text(_ source: String = answer) -> TranscriptProseContainerView {
        let view = TranscriptProseContainerView()
        let blocks = TranscriptMarkdownDocument(source).blocks.enumerated().map {
            TranscriptProseBlock(block: $1, path: [$0])
        }
        view.update(blocks: blocks, style: TranscriptProseStyle())
        return view
    }

    func testAMessageMeasuredOutsideTheWindowDrawsItsTextsAtTheirOwnWidth() throws {
        let controller = NSHostingController(rootView: AnyView(
            ConversationAgentMessage(itemID: "answer", harness: .claudeCode, text: Self.answer, isCommentary: false,
                                     isStreaming: false)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        ))
        controller.sizingOptions = []
        let height = ceil(controller.sizeThatFits(in: CGSize(width: 291, height: CGFloat.greatestFiniteMagnitude)).height)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 291, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 291, height: 300))
        let content = FlippedView(frame: NSRect(x: 0, y: 0, width: 291, height: height))
        scroll.documentView = content
        window.contentView = scroll
        content.addSubview(controller.view)
        controller.view.frame = NSRect(x: 0, y: 0, width: 291, height: height)
        content.scroll(NSPoint(x: 0, y: height - 300))
        for _ in 0..<4 {
            scroll.layoutSubtreeIfNeeded()
            scroll.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let texts = TranscriptProseRenderingTests.proseTextViews(in: content).compactMap {
            $0.superview as? TranscriptProseContainerView
        }
        XCTAssertFalse(texts.isEmpty)
        for text in texts {
            XCTAssertEqual(text.laidOutHeight, ceil(text.bounds.height), "The text draws laid out at the width it shows at")
        }
        let bitmap = try WindowlessRender.capture(scroll)
        let scale = CGFloat(bitmap.pixelsHigh) / scroll.bounds.height
        let lowest = (0..<bitmap.pixelsHigh).reversed().first { y in
            stride(from: 0, to: bitmap.pixelsWide, by: 2).contains { x in
                (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.5
            }
        } ?? 0
        let last = try XCTUnwrap(texts.max { $0.convert($0.bounds, to: scroll).maxY < $1.convert($1.bounds, to: scroll).maxY })
        let textBottom = last.convert(last.bounds, to: scroll).maxY
        let band = textBottom - CGFloat(lowest) / scale
        print(String(format: "[reopen-gap] unit: %.0f pt between the last drawn line and the bottom of its text", band))
        XCTAssertLessThanOrEqual(band, 12, "The last line is drawn at the bottom of its text")
        try WindowlessRender.writePNG(bitmap, to: WindowlessRender.directory("reopen-gap").appending(path: "unit-message-end.png"))
    }

    func testATextMeasuredAtTheNextWidthIsLaidOutAtTheWidthItShowsAt() {
        let text = text()
        let narrow = text.size(forWidth: 291).height
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
        let content = FlippedView(frame: NSRect(x: 0, y: 0, width: 700, height: narrow))
        scroll.documentView = content
        window.contentView = scroll
        content.addSubview(text)
        text.frame = NSRect(x: 0, y: 0, width: 291, height: narrow)
        func settle() {
            for _ in 0..<3 {
                scroll.layoutSubtreeIfNeeded()
                scroll.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        content.scroll(NSPoint(x: 0, y: narrow - 300))
        settle()
        let wide = text.size(forWidth: 671).height
        XCTAssertEqual(text.size(forWidth: 291).height, narrow)
        settle()
        XCTAssertEqual(text.laidOutHeight, narrow, "Measured at the next width, still laid out at its own")
        content.frame.size.height = wide
        text.frame.size = NSSize(width: 671, height: wide)
        content.scroll(NSPoint(x: 0, y: wide - 300))
        settle()
        XCTAssertEqual(text.laidOutHeight, wide, "Moved to the next width, laid out there")

        let before = text.newWidthLayouts
        text.viewWillStartLiveResize()
        let proposals: [CGFloat?] = [600, 530, 291, nil, .infinity]
        for width in proposals {
            XCTAssertEqual(text.size(forWidth: width).height, wide)
            if let width, width.isFinite { text.frame.size.width = width }
            text.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(text.newWidthLayouts, before, "Tracking a drag keeps the previous exact layout")
        XCTAssertEqual(text.size(forWidth: 0).width, 0)
        text.viewDidEndLiveResize()
        let final = text.size(forWidth: 291)
        text.frame.size = final
        settle()
        XCTAssertEqual(final.height, narrow)
        XCTAssertEqual(text.laidOutHeight, narrow)
        XCTAssertEqual(text.newWidthLayouts - before, 1, "Only the final width is laid out whole")

        text.viewWillStartLiveResize()
        let streamed = Self.answer + "\n\nA paragraph that arrived during the drag."
        text.update(blocks: TranscriptMarkdownDocument(streamed).blocks.enumerated().map {
            TranscriptProseBlock(block: $1, path: [$0])
        }, style: TranscriptProseStyle())
        let grown = text.size(forWidth: 291)
        XCTAssertGreaterThan(grown.height, narrow, "New words end deferral instead of retaining a stale height")
        text.frame.size = grown
        settle()
        XCTAssertEqual(text.laidOutHeight, grown.height)
        text.viewDidEndLiveResize()

        text.viewWillStartLiveResize()
        text.removeFromSuperview()
        let detached = text.size(forWidth: 530)
        XCTAssertLessThan(detached.height, grown.height, "A task detached during tracking does not keep a stale layout")
        text.viewWillStartLiveResize()
        XCTAssertFalse(text.isDeferringResize, "A detached hosting is not a visible conversation")
    }

    func testTextsFollowNoConversationsClipView() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        window.contentView = root
        func conversation(at x: CGFloat) -> (scroll: NSScrollView, content: FlippedView) {
            let scroll = NSScrollView(frame: NSRect(x: x, y: 0, width: 300, height: 300))
            let content = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 4_000))
            scroll.documentView = content
            root.addSubview(scroll)
            return (scroll, content)
        }
        func settle() {
            for _ in 0..<3 {
                root.layoutSubtreeIfNeeded()
                root.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func marked(_ texts: [TranscriptProseContainerView]) -> Int { texts.filter(\.textView.needsLayout).count }
        let first = conversation(at: 0)
        var top: CGFloat = 0
        let texts = (0..<6).map { _ in
            let text = text()
            text.frame = NSRect(x: 0, y: top, width: 291, height: text.size(forWidth: 291).height)
            top = text.frame.maxY
            first.content.addSubview(text)
            return text
        }
        XCTAssertGreaterThan(top, 900, "Texts well below the view")
        first.scroll.frame.size.height = 299
        settle()
        let below = texts.filter { $0.frame.minY > 400 }
        first.scroll.contentView.scroll(to: NSPoint(x: 0, y: 20))
        XCTAssertEqual(marked(below), 0, "A scroll marked texts it neither brings into view nor out of it")
        settle()

        let second = conversation(at: 300)
        for text in texts { second.content.addSubview(text) }
        settle()
        first.scroll.frame.size.height = 290
        XCTAssertEqual(marked(texts), 0, "Moved texts follow the clip view of the conversation they left")
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

@MainActor
final class ConversationReopenGapRenderingTests: XCTestCase {
    typealias Window = ConversationBlankFrameTests.Window

    static let largestSpaceAboveTheRequest: CGFloat = 64
    static let largestSpaceBelowTheLastLine: CGFloat = 80

    struct Check: CustomStringConvertible {
        let name: String
        let misplacedTexts: [String]
        let textCount: Int
        let spaceAboveRequest: CGFloat?
        let spaceBelowLastLine: CGFloat

        var description: String {
            String(format: "%@: space above the latest request %@ pt, under the last line %.0f pt, %d of %d texts laid out at another height %@",
                   name, spaceAboveRequest.map { String(format: "%.0f", $0) } ?? "-", spaceBelowLastLine,
                   misplacedTexts.count, textCount, misplacedTexts.prefix(4).joined(separator: ", "))
        }
    }

    func testOpeningTasksAgainLeavesNoGapAboveTheLatestRequestInLight() throws {
        try run(.light, everyWay: true)
    }

    func testOpeningTasksAgainLeavesNoGapAboveTheLatestRequestInDark() throws {
        try run(.dark, everyWay: false)
    }

    private func run(_ appearance: WindowlessRender.Appearance, everyWay: Bool) throws {
        let window = try ConversationBlankFrameTests.makeWindow([
            .claude("Claude", turns: 18), .savedClaude("Saved", turns: 214), .codex("Codex", turns: 60),
            .savedCodex("SavedCodex", turns: 60, cached: false),
            .claude("B", turns: 2), .claude("C", turns: 2), .claude("D", turns: 2), .claude("E", turns: 2)
        ], for: self)
        defer { window.close() }
        window.host.window.appearance = NSAppearance(named: appearance.appKitName)
        let subjects = [(0, "claude"), (1, "saved-claude"), (2, "codex"), (3, "saved-codex")]
        let others = [4, 5, 6, 7]
        var checks: [Check] = []
        func check(_ index: Int, _ name: String) throws {
            window.show(index)
            window.host.settle(passes: 20)
            checks.append(try self.check(window, name: "\(name)-\(appearance.suffix)"))
            FileHandle.standardError.write(Data("reopen gap: \(name)-\(appearance.suffix) checked\n".utf8))
        }
        window.show(others[0])
        for (index, name) in subjects { try check(index, "\(name)-first") }
        for index in others { window.show(index) }
        for (index, name) in subjects {
            try check(index, "\(name)-after-four-others")
            for other in others { window.show(other) }
        }
        guard everyWay else { return try report(checks) }
        for (index, name) in subjects {
            window.show(others[0])
            try check(index, "\(name)-kept")
        }
        resize(window, to: NSSize(width: 1280, height: 800))
        for (index, name) in subjects {
            for other in others { window.show(other) }
            try check(index, "\(name)-wider")
        }
        for (index, name) in subjects {
            resize(window, to: NSSize(width: 1280, height: 800))
            window.show(index)
            window.show(others[0])
            resize(window, to: ConversationBlankFrameTests.size)
            try check(index, "\(name)-narrower-kept")
        }
        try report(checks)
    }

    func testATurnTheFirstReadBeganInsideEndsRightAboveTheLatestRequest() throws {
        let entries = Array(LongConversationFixture.claude(turns: 4).dropFirst(34 + 7 + 2))
        guard case .user = entries[5].content else { return XCTFail("Turn 3 begins with its request") }
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(
                TaskConversationView(harness: .claudeCode, workspaceURL: LongConversationFixture.workspace,
                                     entries: entries, sessionStatus: .ready, latestTurnIsComplete: true,
                                     renderState: ConversationRenderState())
                    .environment(\.colorScheme, appearance.colorScheme)
                    .frame(width: 640, height: 600)
                    .background(ParityTheme.canvas),
                size: NSSize(width: 640, height: 600), appearance: appearance)
            defer { host.close() }
            host.settle(passes: 20)
            let scroll = try XCTUnwrap(Self.all(host.hosting).compactMap { $0 as? NSScrollView }
                .max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
            let check = try Self.check(scroll, in: host.hosting, capture: host.capture(),
                                       name: "head-turn-\(appearance.suffix)")
            print("[reopen-gap] \(check)")
            XCTAssertEqual(check.misplacedTexts, [], check.name)
            let space = try XCTUnwrap(check.spaceAboveRequest, "\(check.name): the latest request is in view")
            XCTAssertLessThanOrEqual(space, Self.largestSpaceAboveTheRequest, "\(check)")
        }
    }

    func testBenchmarkOpeningATaskWhoseTurnsWereLetGo() throws {
        guard ProcessInfo.processInfo.environment["NHC_PERF_BENCH"] == "1" else {
            throw XCTSkip("Set NHC_PERF_BENCH=1 to run the benchmark")
        }
        let window = try ConversationBlankFrameTests.makeWindow([
            .claude("Middling", turns: 20), .claude("Long", turns: 300),
            .claude("B", turns: 2), .claude("C", turns: 2), .claude("D", turns: 2), .claude("E", turns: 2)
        ], for: self)
        defer { window.close() }
        var lines: [String] = []
        func measure() {
            for round in 0..<4 {
                for (index, name) in [(0, "20 turns"), (1, "300 turns")] {
                    for other in 2...5 { autoreleasepool { window.show(other) } }
                    let cost = autoreleasepool { window.switchCost(to: index) }
                    if round > 0 {
                        lines.append("\(name): \(cost)")
                        cost.record("reopen-\(name.replacingOccurrences(of: " ", with: "-"))-let-go")
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["NHC_PERF_BENCH_ACCESSIBILITY"] == "1" {
            WindowlessRender.withAccessibilityTree {
                _ = WindowlessRender.accessibilityElements(in: window.host.hosting)
                measure()
            }
        } else {
            measure()
        }
        for line in lines { print("[reopen-cost] \(line)") }
    }

    private func resize(_ window: Window, to size: NSSize) {
        guard window.host.window.contentView?.frame.size != size else { return }
        window.host.window.setContentSize(size)
        window.host.settle(passes: 10)
    }

    private func report(_ checks: [Check]) throws {
        for check in checks { print("[reopen-gap] \(check)") }
        for check in checks {
            XCTAssertEqual(check.misplacedTexts, [], "\(check.name): every text is laid out at the height it takes")
            if let space = check.spaceAboveRequest {
                XCTAssertLessThanOrEqual(space, Self.largestSpaceAboveTheRequest, "\(check.name): \(check)")
            }
            XCTAssertLessThanOrEqual(check.spaceBelowLastLine, Self.largestSpaceBelowTheLastLine, "\(check.name): \(check)")
        }
        XCTAssertGreaterThan(checks.filter { $0.spaceAboveRequest != nil }.count, checks.count / 2)
    }

    private func check(_ window: Window, name: String) throws -> Check {
        let scroll = try XCTUnwrap(BlankFrameProbe.conversationScrollView(in: window.host.hosting, minX: SidebarWidth.minimum))
        return try Self.check(scroll, in: window.host.hosting, capture: window.host.capture(), name: name)
    }

    static func check(_ scroll: NSScrollView, in root: NSView, capture: WindowlessRender.Capture, name: String) throws -> Check {
        let document = try XCTUnwrap(scroll.documentView)
        let texts = all(document).compactMap { $0 as? TranscriptProseContainerView }
            .filter { $0.window != nil && $0.bounds.height > 0 }
        let misplaced = texts.filter { abs($0.laidOutHeight - ceil($0.bounds.height)) > 1 }.map {
            String(format: "%.0f/%.0f", $0.laidOutHeight, $0.bounds.height)
        }
        if let directory = try? WindowlessRender.directory("reopen-gap") {
            try WindowlessRender.writePNG(capture.bitmap, to: directory.appending(path: "\(name).png"))
        }
        return Check(name: name, misplacedTexts: misplaced, textCount: texts.count,
                     spaceAboveRequest: spaceAboveLatestRequest(scroll: scroll, document: document, in: root,
                                                                capture: capture),
                     spaceBelowLastLine: spaceBelowLastLine(scroll: scroll, in: root, capture: capture))
    }

    private static func spaceBelowLastLine(scroll: NSScrollView, in root: NSView, capture: WindowlessRender.Capture) -> CGFloat {
        let column = scroll.convert(scroll.bounds, to: root)
        let scale = capture.backingScaleFactor
        let drawn = drawnRows(in: capture.bitmap, column: column, scale: scale)
        var row = Int(column.maxY * scale) - 1
        while row > Int(column.minY * scale), !drawn(row) { row -= 1 }
        return (column.maxY * scale - CGFloat(row)) / scale
    }

    private static func drawnRows(in bitmap: NSBitmapImageRep, column: CGRect, scale: CGFloat) -> (Int) -> Bool {
        let canvas = luminance(bitmap.colorAt(x: Int((column.minX + 4) * scale), y: Int(column.midY * scale)))
        return { row in
            stride(from: Int((column.minX + 40) * scale), to: Int((column.maxX - 40) * scale), by: 2).contains { x in
                abs(luminance(bitmap.colorAt(x: x, y: row)) - canvas) > 0.3
            }
        }
    }

    private static func spaceAboveLatestRequest(scroll: NSScrollView, document: NSView, in root: NSView,
                                                capture: WindowlessRender.Capture) -> CGFloat? {
        func turns(_ view: NSView) -> [NSView] {
            view is NSHostingView<AnyView> ? [view] : view.subviews.flatMap(turns)
        }
        guard let latest = turns(document).max(by: {
            $0.convert($0.bounds, to: document).minY < $1.convert($1.bounds, to: document).minY
        }) else { return nil }
        let column = scroll.convert(scroll.bounds, to: root)
        let top = latest.convert(latest.bounds, to: root).minY
        guard top > column.minY + 1, top < column.maxY else { return nil }
        let scale = capture.backingScaleFactor
        let drawn = drawnRows(in: capture.bitmap, column: column, scale: scale)
        var row = Int(top * scale) - 1
        while row > Int(column.minY * scale), !drawn(row) { row -= 1 }
        return (top * scale - CGFloat(row)) / scale
    }

    private static func luminance(_ color: NSColor?) -> CGFloat {
        guard let color = color?.usingColorSpace(.sRGB) else { return 0 }
        return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
    }

    private static func all(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(all)
    }
}
