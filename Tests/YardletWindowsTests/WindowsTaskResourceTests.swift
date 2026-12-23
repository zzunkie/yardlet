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
        order.choose(.memory)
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

    func testARowSaysEveryColumn() {
        let words = TaskResourceLine.words(rows[3])
        XCTAssertEqual(words[.cpu], "–")
        XCTAssertEqual(words[.processes], "1")
        let name = TaskResourceLine.name(rows[0])
        XCTAssertTrue(name.hasPrefix("Beta, Yardlet, \(L10n.string("CPU %")) 12"))
        XCTAssertTrue(name.hasSuffix("\(L10n.string("Processes")) 4"))
    }
}
