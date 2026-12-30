import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ConversationMessageMarksTests: XCTestCase {
    private let entry = TranscriptEntry(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), content: .user(text: ""))

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    private func message(_ id: String, _ text: String, images: Int = 0, from sender: TaskMessage? = nil,
                         notice: Bool = false, readByQuestionCard: Bool = false) -> ConversationItem {
        let attached = (0..<images).map { TranscriptImageAttachment(url: nil, name: "\($0).png") }
        return ConversationItem(id: id, kind: .userMessage(text: text, images: attached), phase: .completed,
                                source: .transcript(entry), taskMessage: sender, isSystemNotice: notice,
                                isReadByQuestionCard: readByQuestionCard)
    }

    private func scheduled(_ id: String, _ text: String, claude: ClaudeScheduledPrompt.Kind? = nil) -> ConversationItem {
        ConversationItem(id: id, kind: .scheduledTaskMessage(.init(instructions: text, currentTimeISO: "",
                                                                   claudeSchedule: claude)),
                         phase: .completed, source: .transcript(entry))
    }

    private func answer(_ id: String, _ text: String) -> ConversationItem {
        ConversationItem(id: id, kind: .answer(text: text, isStreaming: false), phase: .completed,
                         source: .transcript(entry))
    }

    private func turn(_ id: String, prompt: [ConversationItem] = [], work: [ConversationItem] = [],
                      answers: [ConversationItem] = []) -> ConversationTurn {
        ConversationTurn(id: id, status: .completed, timing: ConversationTurnTiming(), prompt: prompt, work: work,
                         answers: answers)
    }

    private let told = TaskMessage(senderID: UUID().uuidString, senderName: "Polish the login copy",
                                   body: "Fixed three places")

    func testMarksTakePeopleSchedulesAndOtherTasksButNeverNotices() {
        let rows = [
            turn("a", prompt: [message("p1", "  Fix the slow login \n and explain why")],
                 work: [message("t1", "Fixed three places", from: told), message("n1", "Compacted", notice: true),
                        message("q1", "Yes", readByQuestionCard: true), scheduled("s1", "Check the nightly build"),
                        answer("x0", "Checking")]),
            turn("b", prompt: [message("p2", "", images: 2)]),
            turn("c", prompt: [message("p3", "", images: 1)], answers: [answer("x", "Done")]),
            turn("d", prompt: [scheduled("s2", "", claude: .checkIn)])
        ]
        let index = ConversationMarkIndex(rows: rows)
        XCTAssertEqual(index.marks.map(\.id), ["p1", "t1", "s1", "p2", "p3", "s2"])
        XCTAssertEqual(index.marks.map(\.kind), [.person, .task, .scheduled, .person, .person, .scheduled])
        XCTAssertEqual(index.marks.map(\.isPinnable), [true, false, true, true, true, true])
        XCTAssertEqual(index.marks[5].title, ClaudeScheduledPrompt.Kind.checkIn.label)
        NewDesign.isOn = true
        XCTAssertEqual(rows[0].workKeptWhenFolded.map(\.id), ["t1", "s1", "x0"],
                       "Every message with a mark stays in view when the work folds")
        XCTAssertEqual(index.marks[0].title, "Fix the slow login")
        XCTAssertEqual(index.marks[1].sender, told)
        XCTAssertEqual(index.marks[3].title, L10n.format("%lld images", Int64(2)))
        XCTAssertEqual(index.marks[4].title, L10n.string("Image"))
        XCTAssertEqual(index.marks.map(\.rowID), ["a", "a", "a", "b", "c", "d"])
    }

    private func layout(_ kinds: [ConversationMark.Kind?], height: CGFloat = 100)
        -> (ConversationMarkIndex, ConversationRowGeometry) {
        let rows = kinds.enumerated().map { index, kind -> ConversationTurn in
            let id = "r\(index)"
            switch kind {
            case .person?: return turn(id, prompt: [message("m\(index)", "Person \(index)")])
            case .scheduled?: return turn(id, prompt: [scheduled("m\(index)", "Schedule \(index)")])
            case .task?: return turn(id, prompt: [message("m\(index)", "Told \(index)", from: told)])
            case nil: return turn(id, answers: [answer("a\(index)", "Answer")])
            }
        }
        let geometry = ConversationRowGeometry(ids: rows.map(\.id), heights: Array(repeating: height, count: rows.count))
        return (ConversationMarkIndex(rows: rows), geometry)
    }

    func testPinsTheNearestMessageAboveOnlyWhenNoneIsInView() {
        let (index, geometry) = layout([.person, nil, .task, nil, .person, nil, .scheduled, nil, .task, nil])
        func reading(_ top: CGFloat, _ bottom: CGFloat, spans: [String: ClosedRange<CGFloat>] = [:])
            -> ConversationMarkReading {
            index.reading(in: geometry, top: top, bottom: bottom, atEnd: false) { spans[$0] }
        }
        XCTAssertNil(reading(0, 90).pinned, "The first message is in view")
        XCTAssertNil(reading(380, 480).pinned, "A message starting inside the viewport is in view")
        XCTAssertEqual(reading(450, 550).pinned, 2, "The nearest person message above is pinned")
        XCTAssertEqual(reading(450, 550).active, 2)
        XCTAssertNil(reading(450, 550, spans: ["m4": 0...60]).pinned, "A tall message still in view is not pinned")
        XCTAssertEqual(reading(470, 570, spans: ["m4": 0...60]).pinned, 2)
        XCTAssertEqual(reading(850, 950).pinned, 3, "Another task's message is skipped for the schedule above it")
        XCTAssertEqual(reading(850, 950).active, 4, "Another task's message is still where the reader is")
        XCTAssertEqual(reading(900, 1000, spans: ["m8": 0...20]).pinned, 3)
        XCTAssertEqual(reading(250, 350).pinned, 0, "Another task's message in view does not hide the pin")
        let tasksOnly = layout([.task, nil, nil])
        XCTAssertNil(tasksOnly.0.reading(in: tasksOnly.1, top: 150, bottom: 250, atEnd: false) { _ in nil }.pinned)
        XCTAssertEqual(index.reading(in: geometry, top: 900, bottom: 1000, atEnd: true) { _ in nil }.active, 4)
    }

    func testTheWindowCentersOnTheActiveMarkAndTheDashesKeepTheirWidths() {
        XCTAssertEqual(ConversationMarkWindow.capacity(height: 600), 25)
        XCTAssertEqual(ConversationMarkWindow.range(count: 10, active: 3, capacity: 25), 0..<10)
        XCTAssertEqual(ConversationMarkWindow.range(count: 100, active: 50, capacity: 25), 38..<63)
        XCTAssertEqual(ConversationMarkWindow.range(count: 100, active: 2, capacity: 25), 0..<25)
        XCTAssertEqual(ConversationMarkWindow.range(count: 100, active: 99, capacity: 25), 75..<100)
        XCTAssertEqual(ConversationMarkWindow.range(count: 100, active: nil, capacity: 25), 75..<100)
        let person = ConversationMark(id: "p", rowID: "r", kind: .person, text: "Hi")
        let schedule = ConversationMark(id: "s", rowID: "r", kind: .scheduled, text: "Hi")
        let task = ConversationMark(id: "t", rowID: "r", kind: .task, text: "Hi", sender: told)
        XCTAssertEqual(ConversationDesignTurnMarks.width(of: person, isActive: false), 12)
        XCTAssertEqual(ConversationDesignTurnMarks.width(of: schedule, isActive: false), 12)
        XCTAssertEqual(ConversationDesignTurnMarks.width(of: task, isActive: false), 7)
        XCTAssertEqual(ConversationDesignTurnMarks.width(of: task, isActive: true), 18)
        XCTAssertEqual(ConversationDesignTurnMarks.thickness(isActive: true), 3)
        XCTAssertEqual(ConversationDesignTurnMarks.thickness(isActive: false), 2)
    }

    func testKeyboardOpensMovesJumpsAndCloses() {
        var keys = ConversationMarkKeyboard()
        XCTAssertEqual(keys.press(.escape, count: 5, active: 2), .ignored)
        XCTAssertEqual(keys.press(.down, count: 5, active: 2), .jump(3), "Arrows step through messages while closed")
        XCTAssertEqual(keys.press(.space, count: 5, active: 2), .handled)
        XCTAssertEqual(keys, ConversationMarkKeyboard(isOpen: true, choice: 2))
        XCTAssertEqual(keys.press(.up, count: 5, active: 2), .handled)
        XCTAssertEqual(keys.press(.up, count: 5, active: 2), .handled)
        XCTAssertEqual(keys.press(.up, count: 5, active: 2), .handled)
        XCTAssertEqual(keys.choice, 0)
        XCTAssertEqual(keys.press(.enter, count: 5, active: 2), .jump(0))
        XCTAssertFalse(keys.isOpen)
        XCTAssertEqual(keys.press(.enter, count: 5, active: nil), .handled)
        XCTAssertEqual(keys.choice, 4)
        XCTAssertEqual(keys.press(.escape, count: 5, active: nil), .handled)
        XCTAssertEqual(keys, ConversationMarkKeyboard())

        XCTAssertEqual(keys.press(.space, count: 2, active: 0, hasMore: true), .handled)
        XCTAssertEqual(keys.press(.up, count: 2, active: 0, hasMore: true), .handled)
        XCTAssertEqual(keys.press(.up, count: 2, active: 0, hasMore: true), .handled)
        XCTAssertEqual(keys.choice, ConversationMarkKeyboard.more, "Earlier history is the first row of the list")
        XCTAssertEqual(keys.press(.enter, count: 2, active: 0, hasMore: true), .loadMore)
        XCTAssertTrue(keys.isOpen)
        keys.focusMoved(to: .list(1), pointerInside: false)
        XCTAssertEqual(keys, ConversationMarkKeyboard(isOpen: true, choice: 1), "Focus inside the list keeps it open")
        keys.focusMoved(to: .railMore, pointerInside: false)
        XCTAssertTrue(keys.isOpen)
        keys.focusMoved(to: nil, pointerInside: true)
        XCTAssertTrue(keys.isOpen)
        keys.focusMoved(to: nil, pointerInside: false)
        XCTAssertFalse(keys.isOpen)
    }

    private func longRows(_ count: Int) -> [ConversationTurn] {
        (0..<count).map { index in
            let prompt = index % 7 == 3 ? message("m\(index)", "Told \(index)", from: told)
                : index % 11 == 5 ? scheduled("m\(index)", "Schedule \(index)") : message("m\(index)", "Person \(index)")
            return turn("r\(index)", prompt: [prompt], answers: [answer("a\(index)", "Answer \(index)")])
        }
    }

    private func queryCost(rows count: Int) -> (spans: Double, nanoseconds: Double) {
        let rows = longRows(count)
        let index = ConversationMarkIndex(rows: rows)
        let geometry = ConversationRowGeometry(ids: rows.map(\.id), heights: (0..<count).map { CGFloat(120 + $0 % 5 * 40) })
        var spans = 0
        let queries = 4_000
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for query in 0..<queries {
            let top = CGFloat(query) / CGFloat(queries) * (geometry.contentHeight - 700)
            _ = index.reading(in: geometry, top: top, bottom: top + 700, atEnd: false) { _ in
                spans += 1
                return 0...40
            }
        }
        let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / Double(queries)
        return (Double(spans) / Double(queries), cost)
    }

    func testFiveThousandMessagesAreQueriedInLogarithmicTimeAndStreamingPublishesNothing() async throws {
        let small = queryCost(rows: 500)
        let large = queryCost(rows: 5_000)
        print("[marks] 500 rows: \(small.spans) spans, \(Int(small.nanoseconds)) ns per scroll query; "
              + "5,000 rows: \(large.spans) spans, \(Int(large.nanoseconds)) ns per scroll query")
        XCTAssertLessThan(large.spans, 12, "A query reads only the messages near the viewport")
        XCTAssertLessThan(large.spans, small.spans + 2)
        XCTAssertLessThan(large.nanoseconds, 200_000)

        var rows = longRows(5_000)
        let tracker = ConversationMarkTracker()
        var requeries = 0
        tracker.requery = { requeries += 1 }
        let built = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        tracker.update(rows: rows)
        let buildCost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - built) / 1e6
        try await waitUntil { tracker.marks.count == 5_000 }
        let geometry = ConversationRowGeometry(ids: rows.map(\.id), heights: Array(repeating: 160, count: rows.count))
        tracker.observe(geometry, top: 160 * 2_500 + 40, bottom: 160 * 2_500 + 140, atEnd: false, deferred: false)
        XCTAssertEqual(tracker.pinned?.id, "m2500")
        let published = tracker.publications
        let marks = tracker.marks

        for offset in stride(from: CGFloat(1), to: 40, by: 1) {
            tracker.observe(geometry, top: 160 * 2_500 + offset, bottom: 160 * 2_500 + offset + 100, atEnd: false,
                            deferred: false)
        }
        var streamCost: UInt64 = 0
        for character in 0..<200 {
            rows[4_999].answers[0].kind = .answer(text: "Answer " + String(repeating: "a", count: character),
                                                  isStreaming: true)
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            tracker.update(rows: rows)
            streamCost += clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
        }
        try await Task.sleep(for: .milliseconds(50))
        print("[marks] 5,000 rows: index built in \(buildCost) ms, "
              + "\(Double(streamCost) / 200 / 1_000) µs per streamed delta")
        XCTAssertEqual(tracker.publications, published, "Scrolling within a turn and streaming publish nothing")
        XCTAssertTrue(tracker.marks.sharesStorage(with: marks))
        XCTAssertLessThan(Double(streamCost) / 200 / 1e6 * 10, buildCost, "A streamed delta reads no message text")

        rows.append(turn("r5000", prompt: [message("m5000", "One more")]))
        tracker.update(rows: rows)
        try await waitUntil { tracker.marks.count == 5_001 }
        XCTAssertGreaterThan(tracker.publications, published)
        XCTAssertGreaterThan(requeries, 0)
    }

    func testPinAndMarksRedrawOnlyWhenTheirMessageChanges() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let rows = longRows(400)
        let tracker = ConversationMarkTracker()
        tracker.update(rows: rows)
        try await waitUntil { tracker.marks.count == 400 }
        let geometry = ConversationRowGeometry(ids: rows.map(\.id), heights: Array(repeating: 160, count: rows.count))
        tracker.observe(geometry, top: 160 * 200 + 40, bottom: 160 * 200 + 140, atEnd: false, deferred: false)
        let host = WindowlessRender.Host(
            ConversationDesignFinding(tracker: tracker, hasMoreTurns: false, onJump: { _ in }, onLoadMore: {})
                .frame(width: 900, height: 700),
            size: NSSize(width: 900, height: 700), appearance: .light)
        defer { host.close() }
        host.settle(passes: 6)
        ViewBodyCensus.isEnabled = true
        defer {
            ViewBodyCensus.isEnabled = false
            ViewBodyCensus.reset()
        }
        ViewBodyCensus.reset()
        for offset in stride(from: CGFloat(1), to: 40, by: 3) {
            tracker.observe(geometry, top: 160 * 200 + offset, bottom: 160 * 200 + offset + 100, atEnd: false,
                            deferred: false)
            host.settle(passes: 1, interval: 0.005)
        }
        XCTAssertEqual(ViewBodyCensus[.conversationPinnedMessage], 0)
        XCTAssertEqual(ViewBodyCensus[.conversationTurnMarks], 0)
        tracker.observe(geometry, top: 160 * 230 + 40, bottom: 160 * 230 + 140, atEnd: false, deferred: false)
        host.settle(passes: 3)
        XCTAssertGreaterThan(ViewBodyCensus[.conversationPinnedMessage], 0)
        XCTAssertGreaterThan(ViewBodyCensus[.conversationTurnMarks], 0)
        let labels = host.accessibilityElements().map(\.label)
        XCTAssertTrue(labels.contains("Person 230"), "\(labels)")
        let rail = host.accessibilityElements().first { $0.label == L10n.string("Messages in this conversation") }
        XCTAssertEqual(rail?.value, L10n.format("Message %lld of %lld", Int64(231), Int64(400)))
    }

    func testTheListNamesEverySenderAndMarksWhereTheReaderIs() throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let marks = [
            ConversationMark(id: "1", rowID: "a", kind: .person, text: "Why is login slow?"),
            ConversationMark(id: "2", rowID: "b", kind: .task, text: "Fixed three places", sender: told),
            ConversationMark(id: "3", rowID: "c", kind: .scheduled, text: "Check the nightly build"),
            ConversationMark(id: "4", rowID: "d", kind: .person, text: "", imageCount: 2)
        ]
        let host = WindowlessRender.Host(
            FocusedMarkList(marks: marks).frame(width: 360, height: 400),
            size: NSSize(width: 360, height: 400), appearance: .dark)
        defer { host.close() }
        host.settle(passes: 6)
        let labels = host.accessibilityElements().map(\.label)
        for label in [L10n.string("Load more history"), "Why is login slow?", "Polish the login copy: Fixed three places",
                      "Check the nightly build", L10n.format("%lld images", Int64(2))] {
            XCTAssertTrue(labels.contains(label), "\(label) is missing from \(labels)")
        }
    }

    func testAJumpLeavesRoomForThePinAndScrollingPastTheMessagePinsIt() async throws {
        let rows = longRows(80).map { row -> ConversationTurn in
            var row = row
            row.answers = [answer("a" + row.id, String(repeating: "A long answer line that wraps the column. ", count: 150))]
            if row.id == "r60" {
                row.work = [answer("wa60", String(repeating: "Work that comes before the message. ", count: 60)),
                            message("w60", "Sent while it worked")]
            }
            return row
        }
        let tracker = ConversationMarkTracker()
        tracker.update(rows: rows)
        try await waitUntil { tracker.marks.count == 81 }
        let reading = TranscriptReadingTracker()
        let renderState = ConversationRenderState()
        let context = ConversationItemContext(harness: .claudeCode, workspaceURL: LongConversationFixture.workspace,
                                              actions: ConversationActions())
        func list(_ target: ConversationRowTarget?) -> ConversationRowList {
            ConversationRowList(
                rowIDs: rows.map(\.id), part: { _ in .whole }, row: { index in
                    ConversationTurnHost(turn: rows[index], context: context, handlers: .init(), renderState: renderState)
                }, renderState: renderState, scrollState: .constant(.init(isFollowing: false)), latestRequestID: nil,
                pendingRequestIDs: [], readingTracker: reading, loadEarlier: nil, earlierKey: nil, onReturnToLatest: {},
                target: target, scroller: ConversationRowListScroller(), marks: tracker)
        }
        var finishScroll: (() -> Void)?
        let controller = ConversationRowListController(animateScroll: { clip, origin, done in
            finishScroll = {
                clip.setBoundsOrigin(origin)
                done()
            }
            return true
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        controller.scrollView.layoutSubtreeIfNeeded()
        defer {
            controller.dismantle()
            window.close()
        }
        controller.update(list(nil), environment: .init())
        let target = ConversationRowTarget(rowID: "r40", placement: .top, token: 1, itemID: "m40",
                                           clearance: ConversationDesignPinnedMessage.clearance)
        controller.update(list(target), environment: .init())
        let row = try XCTUnwrap(reading.rowFrame?("r40"))
        let inside = tracker.span(of: "m40")?.lowerBound ?? 0
        XCTAssertEqual(controller.scrollView.contentView.bounds.minY,
                       row.minY + inside - ConversationDesignPinnedMessage.clearance, accuracy: 1)
        try await waitUntil { tracker.span(of: "m40") != nil }
        let span = try XCTUnwrap(tracker.span(of: "m40"))
        XCTAssertLessThan(span.lowerBound, 40, "A message's place is measured inside its own row")
        XCTAssertGreaterThan(span.upperBound, span.lowerBound)
        try await waitUntil { tracker.active == 40 }
        XCTAssertNil(tracker.pinned, "The message jumped to is in view")

        let below = row.minY + 600
        controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: below))
        controller.scrollView.reflectScrolledClipView(controller.scrollView.contentView)
        try await waitUntil { tracker.pinned?.id == "m40" }

        XCTAssertNil(tracker.span(of: "w60"), "The row is not drawn before the jump")
        let deep = ConversationRowTarget(rowID: "r60", placement: .top, animated: true, token: 2, itemID: "w60",
                                         clearance: ConversationDesignPinnedMessage.clearance)
        controller.update(list(deep), environment: .init())
        let finish = try XCTUnwrap(finishScroll)
        finishScroll = nil
        finish()
        try await waitUntil { (tracker.span(of: "w60")?.lowerBound ?? 0) > 200 }
        let far = try XCTUnwrap(reading.rowFrame?("r60"))
        let deepSpan = try XCTUnwrap(tracker.span(of: "w60"))
        try await waitUntil {
            abs(controller.scrollView.contentView.bounds.minY
                - (far.minY + deepSpan.lowerBound - ConversationDesignPinnedMessage.clearance)) < 1
        }
        try await waitUntil { tracker.marks.indices.contains(tracker.active ?? -1) && tracker.marks[tracker.active!].id == "w60" }
    }

    func testTheTurnRailStaysWithoutTheNewDesign() throws {
        let entries = LongConversationFixture.claude(turns: 6)
        for isOn in [false, true] {
            NewDesign.isOn = isOn
            ThemeResolution.invalidate()
            let host = WindowlessRender.Host(
                ConversationTimeline(source: .transcript(entries: entries, harness: .claudeCode, status: .completed,
                                                         latestTurnIsComplete: true))
                    .frame(width: 900, height: 600),
                size: NSSize(width: 900, height: 600), appearance: .light)
            defer { host.close() }
            host.settle(passes: 12)
            let labels = host.accessibilityElements().map(\.label)
            XCTAssertEqual(labels.contains(L10n.format("Turn %lld of %lld", Int64(1), Int64(6))), !isOn, "\(labels)")
            XCTAssertEqual(labels.contains(L10n.string("Messages in this conversation")), isOn, "\(labels)")
        }
    }
}

private struct FocusedMarkList: View {
    let marks: [ConversationMark]
    @FocusState private var focus: ConversationMarkKeyboard.Focus?

    var body: some View {
        ConversationDesignMarkList(marks: marks, active: 1, choice: nil, hasMoreTurns: true, maximumHeight: 600,
                                   focus: $focus, onLoadMore: {}, onPick: { _ in })
    }
}
