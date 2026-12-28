import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskResourceTests: XCTestCase {
    private func row(_ title: String, cpu: Double?, memory: UInt64, count: Int, place: String = "Yardlet") -> TaskResourceMonitor.Row {
        TaskResourceMonitor.Row(id: .task(UUID()), harness: .claudeCode, title: title, location: place, cpuPercent: cpu,
                                memoryBytes: memory << 20, processCount: count)
    }

    private lazy var rows = [
        row("Beta", cpu: 12, memory: 300, count: 4), row("alpha", cpu: 2, memory: 900, count: 9),
        row("Gamma", cpu: 2, memory: 300, count: 1, place: "Claude app"), row("Delta", cpu: nil, memory: 10, count: 1)
    ]

    func testTheHeaviestComesFirst() {
        XCTAssertEqual(TaskResourceOrder().sorted(rows).map(\.title), ["Beta", "alpha", "Gamma", "Delta"])
    }

    func testAColumnOfNumbersStartsWithTheLargestAndTurnsAround() {
        var order = TaskResourceOrder()
        order.choose(.memory)
        XCTAssertEqual(order.sorted(rows).map(\.title), ["alpha", "Beta", "Gamma", "Delta"])
        XCTAssertEqual(order.spokenDirection, L10n.string("Sorted descending"))
        order.choose(.memory)
        XCTAssertEqual(order.spokenDirection, L10n.string("Sorted ascending"))
        XCTAssertEqual(order.sorted(rows).map(\.title), ["Delta", "Beta", "Gamma", "alpha"])
        order.choose(.processes)
        XCTAssertEqual(order.sorted(rows).map(\.title), ["alpha", "Beta", "Gamma", "Delta"])
    }

    func testAColumnOfWordsStartsWithTheFirst() {
        var order = TaskResourceOrder()
        order.choose(.task)
        XCTAssertEqual(order.sorted(rows).map(\.title), ["alpha", "Beta", "Delta", "Gamma"])
        order.choose(.place)
        XCTAssertEqual(order.sorted(rows).map(\.title), ["Gamma", "Beta", "alpha", "Delta"])
    }

    private func usage(_ id: UUID, cpu: Double) -> TaskResourceMonitor.Row {
        TaskResourceMonitor.Row(id: .task(id), harness: .claudeCode, title: "\(cpu)", location: "Yardlet", cpuPercent: cpu,
                                memoryBytes: 1 << 20, processCount: 1)
    }

    func testTheOrderStaysWhileTheListIsInUseAndANewTaskComesLast() {
        let first = UUID(), second = UUID(), gone = UUID(), new = UUID()
        let shown = [first, gone, second].map(TaskResourceOwner.task)
        let rows = [usage(first, cpu: 1), usage(second, cpu: 50), usage(new, cpu: 99)]
        let order = TaskResourceOrder()
        XCTAssertEqual(order.sorted(rows, keeping: shown).map(\.id.taskID), [first, second, new])
        XCTAssertEqual(order.sorted(rows, keeping: []).map(\.id.taskID), [new, second, first])
        XCTAssertEqual(order.sorted(rows).map(\.id.taskID), [new, second, first])
    }

    func testARowSaysEveryColumn() {
        let words = TaskResourceLine.words(rows[3])
        XCTAssertEqual(words[.cpu], "–")
        XCTAssertEqual(words[.processes], "1")
        let name = TaskResourceLine.name(rows[0])
        XCTAssertTrue(name.hasPrefix("Beta, Yardlet, \(L10n.string("CPU %")) 12"))
        XCTAssertTrue(name.hasSuffix("\(L10n.string("Processes")) 4"))
    }

    private final class CountedTable: ProcessTableReading, @unchecked Sendable {
        let mayHoldLeftBehind: Bool
        private let lock = NSLock()
        private var count = 0

        init(mayHoldLeftBehind: Bool) { self.mayHoldLeftBehind = mayHoldLeftBehind }

        var looks: Int { lock.withLock { count } }

        func entries() -> [ProcessTableEntry] {
            lock.withLock { count += 1 }
            return []
        }

        func usage(of processID: Int32) -> ProcessUsageReading? { nil }
    }

    func testAllProcessesAreLookedAtOnlyWhereOneOfOursMayBeLeft() async {
        for mayHold in [false, true] {
            let table = CountedTable(mayHoldLeftBehind: mayHold)
            let engine = TaskResourceEngine(table: table, registry: TaskProcessRegistry())
            _ = await engine.takeSample(TaskResourceRequest(findsServers: true))
            XCTAssertEqual(table.looks, mayHold ? 1 : 0)
        }
    }

    func testTheMonitorRestsWhileNobodyLooksAndIsFreshOnReturn() async throws {
        let table = CountedTable(mayHoldLeftBehind: true)
        let monitor = TaskResourceMonitor(table: table, registry: TaskProcessRegistry())
        monitor.activeInterval = .milliseconds(20)
        monitor.restingInterval = .seconds(600)
        monitor.request = { TaskResourceRequest(findsServers: true) }
        monitor.mayRest = { true }
        monitor.start()
        defer { monitor.stop() }
        for _ in 0..<500 where table.looks < 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(table.looks, 1)
        monitor.lookNow()
        for _ in 0..<500 where table.looks < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(table.looks, 2)
    }

    func testTheMonitorLooksLessOftenWhileNothingRuns() async throws {
        let table = CountedTable(mayHoldLeftBehind: true)
        let monitor = TaskResourceMonitor(table: table, registry: TaskProcessRegistry())
        monitor.activeInterval = .milliseconds(20)
        monitor.backgroundInterval = .seconds(600)
        monitor.request = { TaskResourceRequest(findsServers: true) }
        var isQuiet = true
        monitor.isQuiet = { isQuiet }
        monitor.start()
        defer { monitor.stop() }
        for _ in 0..<500 where table.looks < 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(table.looks, 1)
        isQuiet = false
        for _ in 0..<500 where table.looks < 4 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThanOrEqual(table.looks, 4)
    }

    func testALongLookCountsNoMoreThanTheWindow() {
        let owner = TaskResourceOwner.task(UUID())
        func measured(_ cpu: UInt64, over length: UInt64) -> TaskResourceMeasurement {
            TaskResourceMeasurement(owner: owner, locations: [], processCount: 1, memoryBytes: 0,
                                    cpuNanoseconds: cpu * 1_000_000_000, intervalNanoseconds: length * 1_000_000_000)
        }
        var averager = TaskResourceAverager()
        XCTAssertEqual(averager.update([measured(60, over: 60)])[0].cpuPercent, 100)
        XCTAssertEqual(averager.update([measured(0, over: 10)])[0].cpuPercent, 0)
        _ = averager.update([measured(60, over: 60)])
        XCTAssertEqual(averager.update([measured(0, over: 5)])[0].cpuPercent ?? 0, 100 * 10 / 15, accuracy: 0.01)
    }
}
