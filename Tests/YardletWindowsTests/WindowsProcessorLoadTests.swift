import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsProcessorLoadTests: XCTestCase {
    private let start = ContinuousClock.now
    private let cores = 8

    private func history(_ readings: [(second: Double, idle: UInt64, total: UInt64)]) -> ProcessorHistory {
        var history = ProcessorHistory()
        for reading in readings {
            history.add(ProcessorTimes(idle: reading.idle, total: reading.total), at: start + .seconds(reading.second))
        }
        return history
    }

    private func room(_ busy: Double?) -> Bool {
        SessionToolPolicy.macHasRoom(MacLoad(
            cores: cores, physicalMemory: 32 << 30, loadAverage: ProcessorHistory.loadAverage(busy: busy, cores: cores),
            memoryPressure: .normal, thermalState: .nominal))
    }

    func testTheLoadIsTheDifferenceBetweenTwoReadings() throws {
        let history = history([(0, 9_000, 10_000), (2, 9_100, 10_400)])
        XCTAssertEqual(try XCTUnwrap(history.busy(at: start + .seconds(2))), 0.75, accuracy: 0.001)
        XCTAssertEqual(ProcessorHistory.loadAverage(busy: 0.75, cores: cores), 6)
    }

    func testOneReadingTellsNothingAndStartsNoMoreThanUsual() {
        XCTAssertNil(ProcessorHistory().busy(at: start))
        XCTAssertNil(history([(0, 9_000, 10_000)]).busy(at: start))
        XCTAssertFalse(room(nil))
        let unknown = MacLoad(cores: cores, physicalMemory: 32 << 30,
                              loadAverage: ProcessorHistory.loadAverage(busy: nil, cores: cores),
                              memoryPressure: .normal, thermalState: .nominal)
        XCTAssertNil(SessionToolPolicy.strainedTotal(unknown))
    }

    func testAFullProcessorHasNoRoomAndAQuietOneHas() {
        XCTAssertTrue(room(0.1))
        XCTAssertTrue(room(0.9))
        XCTAssertFalse(room(0.97))
        XCTAssertFalse(room(1))
    }

    func testOnlyTheLastMinuteCounts() throws {
        var readings: [(second: Double, idle: UInt64, total: UInt64)] = []
        for step in 0...60 {
            let second = UInt64(step) * 2
            readings.append((Double(second), min(second, 60) * 100, second * 100))
        }
        XCTAssertEqual(try XCTUnwrap(history(readings).busy(at: start + .seconds(120))), 1, accuracy: 0.001)
    }

    func testSleepAndCountersThatGoBackStartOver() {
        let slept = history([(0, 100, 1_000), (2, 100, 1_400), (3_600, 200, 1_800)])
        XCTAssertNil(slept.busy(at: start + .seconds(3_600)))
        let back = history([(0, 900, 1_000), (2, 1_000, 1_400), (4, 10, 20)])
        XCTAssertNil(back.busy(at: start + .seconds(4)))
        let old = history([(0, 100, 1_000), (2, 100, 1_400)])
        XCTAssertNil(old.busy(at: start + .seconds(60)))
    }

    func testWindowsTellsItsTimesWithoutWaiting() throws {
        let times = try XCTUnwrap(ProcessorTimes.now())
        XCTAssertGreaterThan(times.total, 0)
        XCTAssertLessThanOrEqual(times.idle, times.total)
        let load = WindowsProcessorLoad(), began = ContinuousClock.now
        XCTAssertEqual(load.loadAverage(cores: cores), Double(cores))
        XCTAssertLessThan(ContinuousClock.now - began, .milliseconds(200))
    }
}
