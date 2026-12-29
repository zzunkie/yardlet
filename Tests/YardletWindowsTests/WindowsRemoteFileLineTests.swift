import Foundation
import XCTest
@testable import YardletRemote

final class WindowsRemoteFileLineTests: XCTestCase {
    private final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        var all: [String] { lock.withLock { names } }
        func add(_ name: String) { lock.withLock { names.append(name) } }
    }

    private func until(_ holds: () -> Bool) async throws {
        for _ in 0..<800 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Waited in vain")
    }

    func testAFolderThatHangsHoldsUpOnlyItselfAndKeepsItsOrder() async throws {
        let line = RemoteFileLine(), record = Record(), gate = DispatchSemaphore(value: 0)
        line.add("A") { gate.wait(); record.add("write A") }
        line.add("A") { record.add("read A") }
        line.add("B") { record.add("read B") }
        try await until { record.all == ["read B"] }
        gate.signal()
        try await until { record.all == ["read B", "write A", "read A"] }
    }

    func testOnlySoManyRunAtOnceAndEveryOneRuns() async throws {
        let line = RemoteFileLine(), record = Record(), gate = DispatchSemaphore(value: 0)
        let most = RemoteFileLine.maxAtOnce
        for index in 0..<(most + 3) {
            line.add("\(index)") { record.add("began"); gate.wait(); record.add("ended") }
        }
        try await until { record.all.count == most }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(record.all, Array(repeating: "began", count: most))
        for _ in 0..<(most + 3) { gate.signal() }
        try await until { record.all.filter { $0 == "ended" }.count == most + 3 }
    }

    func testFoldersThatHangDoNotHoldUpTheOthersForLong() async throws {
        let line = RemoteFileLine(slowAfter: 0.05), record = Record(), gate = DispatchSemaphore(value: 0)
        let most = RemoteFileLine.maxAtOnce
        for index in 0..<most { line.add("\(index)") { gate.wait(); record.add("hung") } }
        line.add("0") { record.add("after") }
        line.add("well") { record.add("well") }
        try await until { record.all == ["well"] }
        for _ in 0..<most { gate.signal() }
        try await until { record.all.count == most + 2 }
        XCTAssertTrue(record.all.contains("after"))
    }

    func testAFolderIsOnePlaceHoweverItIsWritten() {
        let one = RemoteFileScope(folder: URL(filePath: "C:/Work/App", directoryHint: .isDirectory))
        let same = RemoteFileScope(folder: URL(filePath: "c:/work/app"))
        XCTAssertEqual(one.place, same.place)
        XCTAssertNotEqual(one.place, RemoteFileScope(folder: URL(filePath: "C:/Work")).place)
    }
}
