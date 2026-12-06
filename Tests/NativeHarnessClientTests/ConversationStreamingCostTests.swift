import AppKit
import Darwin
import Observation
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ConversationStreamingCostTests: XCTestCase {
    struct Cost {
        let finishedTurns: Int
        let perFragment: Double
        let layoutPerFragment: Double
        let layers: Int
        let turnsDrawn: Int
    }

    @Observable
    final class CodexFeed {
        var state: CodexTaskState
        init(_ state: CodexTaskState) { self.state = state }
    }

    private struct CodexHost: View {
        let feed: CodexFeed
        var body: some View {
            TaskConversationView(harness: .codex, workspaceURL: LongConversationFixture.workspace, entries: [],
                                 sessionStatus: .running, codexTaskState: feed.state)
                .frame(width: 900, height: 700)
        }
    }

    func testBenchmarkACodexFragmentInATurnOfManyCalls() throws {
        guard ProcessInfo.processInfo.environment["NHC_PERF_BENCH"] == "1" else {
            throw XCTSkip("Set NHC_PERF_BENCH=1 to run the streaming cost benchmark")
        }
        var costs: [(calls: Int, cost: Cost)] = []
        for round in 0..<3 {
            for calls in [3, 72] {
                let cost = measureCodex(calls: calls)
                if round > 0 { costs.append((calls, cost)) }
            }
        }
        for (calls, cost) in costs {
            print(String(format: "[codex-streaming-cost] %d calls: %.2f ms a fragment (layout %.2f ms), %d layers, %d turns drawn",
                         calls, cost.perFragment * 1000, cost.layoutPerFragment * 1000, cost.layers, cost.turnsDrawn))
            PerfBenchRecord.write("codex-fragment-\(calls)-calls", [
                "perFragmentMs": cost.perFragment * 1000, "layoutPerFragmentMs": cost.layoutPerFragment * 1000,
                "turnsDrawnCount": Double(cost.turnsDrawn)
            ])
        }
    }

    private func measureCodex(calls: Int) -> Cost {
        let finished = (0..<4).map { LongConversationFixture.codexTurn($0) }
        let running = LongConversationFixture.runningCodexTurn(4, request: "Write up what changed", calls: calls, paragraphs: 1)
        var state = LongConversationFixture.codex(threadID: "thread-cost", turns: finished + [running])
        let turn = state.thread!.turns.count - 1, item = state.thread!.turns[turn].items.count - 1
        state.thread!.turns[turn].items[item].lifecycle = .inProgress
        let feed = CodexFeed(state)
        let host = WindowlessRender.Host(CodexHost(feed: feed), size: NSSize(width: 900, height: 700), appearance: .light)
        defer { host.close() }
        host.settle(passes: 20)

        var text = "## Summary\n\nWorking"
        func publish(_ fragment: Int) {
            text += fragment.isMultiple(of: 25) ? "\n\n- point \(fragment) " : " word\(fragment)"
            guard case var .agentMessage(message) = feed.state.thread!.turns[turn].items[item].content else { return }
            message.text = text
            feed.state.thread!.turns[turn].items[item].content = .agentMessage(message)
        }
        for fragment in 0..<20 {
            publish(fragment)
            host.hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date())
        }
        let fragments = 80
        ViewBodyCensus.isEnabled = true
        ViewBodyCensus.reset()
        defer { ViewBodyCensus.isEnabled = false }
        var layout = 0.0
        let start = Self.mainThreadCPU()
        for fragment in 20..<(20 + fragments) {
            publish(fragment)
            let layoutStart = Self.mainThreadCPU()
            host.hosting.layoutSubtreeIfNeeded()
            layout += Self.mainThreadCPU() - layoutStart
            RunLoop.main.run(until: Date())
        }
        let perFragment = (Self.mainThreadCPU() - start) / Double(fragments)
        return Cost(finishedTurns: 4, perFragment: perFragment, layoutPerFragment: layout / Double(fragments),
                    layers: Self.layerCount(host.hosting.layer), turnsDrawn: ViewBodyCensus[.conversationTurn])
    }

    private struct CodexBesideListHost: View {
        let feed: CodexFeed
        let renderState: ConversationRenderState
        var body: some View {
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<400, id: \.self) { row in
                            Text(verbatim: "Task \(row): look at the parser module")
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        }
                    }
                }
                .frame(width: 280)
                TaskConversationView(harness: .codex, workspaceURL: LongConversationFixture.workspace, entries: [],
                                     sessionStatus: .running, codexTaskState: feed.state, renderState: renderState)
            }
            .frame(width: 1338, height: 900)
        }
    }

    func testBenchmarkACodexFragmentBesideAScrollingList() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["NHC_PERF_BENCH"] == "1" else {
            throw XCTSkip("Set NHC_PERF_BENCH=1 to run the streaming cost benchmark")
        }
        let steps = environment["NHC_PERF_STEPS"].flatMap(Int.init) ?? 120
        let answers = (environment["NHC_PERF_ANSWERS"] ?? "none,short,long").split(separator: ",").map(String.init)
        var lines: [String] = []
        for answer in answers {
            for round in 0..<2 {
                lines.append("\(answer) list, round \(round + 1): " + measureBesideList(answer: answer, steps: steps))
            }
        }
        for line in lines { print("[issue-183] \(line)") }
    }

    private func measureBesideList(answer: String, steps: Int) -> String {
        let finished = (0..<4).map { LongConversationFixture.codexTurn($0) }
        let running = LongConversationFixture.runningCodexTurn(4, request: "Write up what changed", calls: 72, paragraphs: 1)
        var state = LongConversationFixture.codex(threadID: "thread-183", turns: finished + [running])
        let turn = state.thread!.turns.count - 1, item = state.thread!.turns[turn].items.count - 1
        state.thread!.turns[turn].items[item].lifecycle = .inProgress
        let earlier = answer == "long"
            ? (0..<24).map { "- Item \($0): the parser returned early on an empty input, so the lexer never saw it." }
                .joined(separator: "\n") + "\n"
            : ""
        let opening = "## Summary\n\n" + earlier + "- Working"
        var text = opening
        guard case var .agentMessage(message) = state.thread!.turns[turn].items[item].content else { return "" }
        message.text = text
        state.thread!.turns[turn].items[item].content = .agentMessage(message)
        let feed = CodexFeed(state)
        func publish(_ fragment: Int) {
            if fragment.isMultiple(of: 130) { text = opening }
            text += fragment.isMultiple(of: 12) ? "\n- Item \(fragment / 12) " : " word\(fragment)"
            guard case var .agentMessage(message) = feed.state.thread!.turns[turn].items[item].content else { return }
            message.text = text
            feed.state.thread!.turns[turn].items[item].content = .agentMessage(message)
        }
        let renderState = ConversationRenderState()
        let host = WindowlessRender.Host(CodexBesideListHost(feed: feed, renderState: renderState),
                                         size: NSSize(width: 1338, height: 900), appearance: .light)
        defer { host.close() }
        host.settle(passes: 20)
        let list = Self.scrollViews(in: host.hosting).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        func step(_ index: Int) {
            if answer != "none" { publish(index) }
            if let list {
                list.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(index % 60) * 24))
                list.reflectScrolledClipView(list.contentView)
            }
            host.hosting.layoutSubtreeIfNeeded()
            host.window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        for index in 0..<10 { step(index) }
        ViewBodyCensus.isEnabled = true
        ViewBodyCensus.reset()
        defer { ViewBodyCensus.isEnabled = false }
        let projected = renderState.projection.counts.projected
        if let file = ProcessInfo.processInfo.environment["NHC_PERF_MARK"] {
            FileManager.default.createFile(atPath: file, contents: Data("\(getpid())".utf8))
        }
        var durations: [Double] = []
        let start = Self.mainThreadCPU()
        for index in 10..<(10 + steps) {
            let stepStart = CACurrentMediaTime()
            step(index)
            durations.append(CACurrentMediaTime() - stepStart)
        }
        let cpu = Self.mainThreadCPU() - start
        durations.sort()
        PerfBenchRecord.write("codex-fragment-beside-a-scrolling-list-\(answer)", [
            "stepMedianMs": durations[durations.count / 2] * 1000, "stepP95Ms": durations[durations.count * 95 / 100] * 1000,
            "mainThreadPerStepMs": cpu / Double(steps) * 1000
        ])
        return String(format: "median step %.1f ms, p95 %.1f ms, main thread %.2f s over %d steps (%.2f ms a step), "
                      + "%d turns drawn whole, %d turns projected, answer %d characters",
                      durations[durations.count / 2] * 1000, durations[durations.count * 95 / 100] * 1000, cpu, steps,
                      cpu / Double(steps) * 1000, ViewBodyCensus[.conversationTurn],
                      renderState.projection.counts.projected - projected, text.count)
    }

    func testBenchmarkACodexCardAddedToAStreamingTurn() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["NHC_PERF_BENCH"] == "1" else {
            throw XCTSkip("Set NHC_PERF_BENCH=1 to run the streaming cost benchmark")
        }
        let cycles = environment["NHC_PERF_CYCLES"].flatMap(Int.init) ?? 2
        var lines: [String] = []
        for besideList in [false, true] {
            for earlierCards in [0, 30] {
                let turn = earlierCards == 0 ? "new" : "long"
                let steps = measureCardsAdded(earlierCards: earlierCards, besideList: besideList, cycles: cycles)
                lines.append("\(turn) turn\(besideList ? " beside a scrolling list" : ""):\n" + Self.describe(steps))
                let added = steps.filter { $0.kind.addsCard }, fragments = steps.filter { !$0.kind.addsCard }
                PerfBenchRecord.write("codex-card-added-\(turn)-turn\(besideList ? "-beside-a-list" : "")", [
                    "cardAddedMedianMs": Self.median(added.map(\.cpu)) * 1000,
                    "cardAddedMaxMs": (added.map(\.cpu).max() ?? 0) * 1000,
                    "fragmentMedianMs": Self.median(fragments.map(\.cpu)) * 1000,
                    "rowsLaidOutPerCardCount": Double(added.reduce(0) { $0 + $1.rowsLaidOut }) / Double(max(added.count, 1)),
                    "stepsOver50MsCount": Double(steps.count { $0.wall > 0.05 })
                ])
            }
        }
        for line in lines { print("[codex-card-added] \(line)") }
    }

    struct CardStep {
        enum Kind: Hashable {
            case fragment(String)
            case added(after: String, card: String)

            var addsCard: Bool { if case .added = self { true } else { false } }
            var name: String {
                switch self {
                case let .fragment(card): "\(card) fragment"
                case let .added(after, card): "\(card) after \(after)"
                }
            }
        }
        let kind: Kind
        let cpu: Double
        let wall: Double
        let rowsDrawn: Int
        let rowsLaidOut: Int
        let rowsMade: Int
    }

    private func measureCardsAdded(earlierCards: Int, besideList: Bool, cycles: Int) -> [CardStep] {
        let finished = (0..<20).map { LongConversationFixture.codexTurn($0) }
        let running = LongConversationFixture.runningCodexTurn(20, request: "Fix the parser", calls: 0, paragraphs: 0)
        var state = LongConversationFixture.codex(threadID: "thread-cards", turns: finished + [running])
        let threadID = state.thread!.id, turnID = state.thread!.turns.last!.id
        let reducer = CodexTaskReducer()
        var sequence: UInt64 = 0
        typealias Notification = (method: String, params: [String: JSONValue])
        func apply(_ notifications: [Notification], to state: inout CodexTaskState) {
            for notification in notifications {
                sequence += 1
                var params = notification.params
                params["threadId"] = .string(threadID)
                params["turnId"] = .string(turnID)
                reducer.applyNotification(method: notification.method, params: .object(params), sequence: sequence, to: &state)
            }
        }
        func item(_ kind: String, _ id: String, _ written: String?) -> JSONValue {
            switch kind {
            case "reasoning":
                .object(["id": .string(id), "type": .string(kind), "summary": .array(written.map { [.string($0)] } ?? []),
                         "content": .array([])])
            case "agentMessage":
                .object(["id": .string(id), "type": .string(kind), "text": .string(written ?? "")])
            default:
                .object(["id": .string(id), "type": .string("commandExecution"), "command": .string("swift build"),
                         "cwd": .string(LongConversationFixture.workspace.path),
                         "status": .string(written == nil ? "inProgress" : "completed"),
                         "aggregatedOutput": written.map(JSONValue.string) ?? .null,
                         "exitCode": written == nil ? .null : .integer(0)])
            }
        }
        func card(_ kind: String, _ id: String, fragments: Int) -> (start: Notification, fragments: [Notification], end: Notification) {
            var written = ""
            let deltas: [Notification] = (1...fragments).map { step in
                let fragment = kind == "commandExecution"
                    ? "[\(step)/400] Compiling Module\(step).swift and linking its objects\n"
                    : step.isMultiple(of: 25) ? "\n\n- point \(step) " : "\(id)-\(step) streamed words, "
                written += fragment
                switch kind {
                case "reasoning":
                    return ("item/reasoning/summaryTextDelta", ["itemId": .string(id), "delta": .string(fragment),
                                                                "summaryIndex": .integer(0)])
                case "agentMessage":
                    return ("item/agentMessage/delta", ["itemId": .string(id), "delta": .string(fragment)])
                default:
                    return ("item/commandExecution/outputDelta", ["itemId": .string(id), "delta": .string(fragment)])
                }
            }
            return (("item/started", ["item": item(kind, id, nil)]), deltas, ("item/completed", ["item": item(kind, id, written)]))
        }
        let pattern = [("reasoning", 40), ("commandExecution", 160), ("agentMessage", 120), ("commandExecution", 80),
                       ("agentMessage", 60)]
        for index in 0..<earlierCards {
            let earlier = card(index.isMultiple(of: 2) ? "commandExecution" : "agentMessage", "earlier-\(index)", fragments: 3)
            apply([earlier.start] + earlier.fragments + [earlier.end], to: &state)
        }

        let feed = CodexFeed(state)
        let renderState = ConversationRenderState()
        let view: AnyView = besideList
            ? AnyView(CodexBesideListHost(feed: feed, renderState: renderState))
            : AnyView(CodexHost(feed: feed))
        let size = besideList ? NSSize(width: 1338, height: 900) : NSSize(width: 900, height: 700)
        let host = WindowlessRender.Host(view, size: size, appearance: .light)
        defer { host.close() }
        host.settle(passes: 20)
        let list = besideList
            ? Self.scrollViews(in: host.hosting).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
            : nil
        var index = 0
        var steps: [CardStep] = []
        func step(_ kind: CardStep.Kind, _ notifications: [Notification], measured: Bool) {
            ViewBodyCensus.reset()
            let cpu = Self.mainThreadCPU(), start = CACurrentMediaTime()
            apply(notifications, to: &feed.state)
            if let list {
                list.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(index % 60) * 24))
                list.reflectScrolledClipView(list.contentView)
            }
            index += 1
            host.hosting.layoutSubtreeIfNeeded()
            host.window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            guard measured else { return }
            steps.append(CardStep(kind: kind, cpu: Self.mainThreadCPU() - cpu, wall: CACurrentMediaTime() - start,
                                  rowsDrawn: ViewBodyCensus[.conversationTurn],
                                  rowsLaidOut: ViewBodyCensus[.conversationRowLaidOut],
                                  rowsMade: ViewBodyCensus[.conversationTurnHosting]))
        }
        ViewBodyCensus.isEnabled = true
        defer { ViewBodyCensus.isEnabled = false }
        var previous: (kind: String, end: Notification)?
        for cycle in 0...cycles {
            for (slot, (kind, fragments)) in pattern.enumerated() {
                let next = card(kind, "card-\(cycle)-\(slot)", fragments: fragments)
                let name = kind == "commandExecution" ? "command" : kind == "agentMessage" ? "message" : kind
                step(.added(after: previous?.kind ?? "request", card: name), (previous.map { [$0.end] } ?? []) + [next.start],
                     measured: cycle > 0)
                for fragment in next.fragments { step(.fragment(name), [fragment], measured: cycle > 0) }
                previous = (name, next.end)
            }
        }
        return steps
    }

    private static func describe(_ steps: [CardStep]) -> String {
        var kinds: [CardStep.Kind] = []
        for step in steps where !kinds.contains(step.kind) { kinds.append(step.kind) }
        let lines = kinds.map { kind in
            let some = steps.filter { $0.kind == kind }
            let count = Double(max(some.count, 1))
            return String(format: "  %@: %.2f ms (max %.2f), rows drawn %.1f, laid out %.1f, made %.1f", kind.name,
                          median(some.map(\.cpu)) * 1000, (some.map(\.cpu).max() ?? 0) * 1000,
                          Double(some.reduce(0) { $0 + $1.rowsDrawn }) / count,
                          Double(some.reduce(0) { $0 + $1.rowsLaidOut }) / count,
                          Double(some.reduce(0) { $0 + $1.rowsMade }) / count)
        }
        return lines.joined(separator: "\n")
            + String(format: "\n  longest step %.1f ms, %d of %d steps over 50 ms",
                     (steps.map(\.wall).max() ?? 0) * 1000, steps.count { $0.wall > 0.05 }, steps.count)
    }

    private static func median(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.sorted()[values.count / 2]
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }

    private static func layerCount(_ layer: CALayer?) -> Int {
        guard let layer else { return 0 }
        return 1 + (layer.sublayers ?? []).reduce(0) { $0 + layerCount($1) }
    }

    private static func mainThreadCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let port = pthread_mach_thread_np(pthread_self())
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
            + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
    }
}
