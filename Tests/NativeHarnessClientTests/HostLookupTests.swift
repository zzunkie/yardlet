import Foundation
import XCTest
@testable import NativeHarnessClient

final class HostLookupTests: XCTestCase {
    private final class Gate: @unchecked Sendable {
        let opened = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var count = 0
        var looks: Int { lock.withLock { count } }
        func look() { lock.withLock { count += 1 } }
    }

    func testLookupsOfOneNameAtOnceShareOneLook() async {
        let gate = Gate(), host = "share-\(UUID().uuidString).test"
        let answers = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    await HostLookup.resolves(host, within: .seconds(30)) { _ in
                        gate.look()
                        gate.opened.wait()
                        return true
                    }
                }
            }
            try? await waitUntil { HostLookup.waiters(on: host) == 3 }
            gate.opened.signal()
            return await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(answers, [true, true, true])
        XCTAssertEqual(gate.looks, 1)
    }

    func testANameThatDoesNotAnswerInTimeReadsAsUnreachableUntilItsLookEnds() async throws {
        let gate = Gate(), host = "slow-\(UUID().uuidString).test"
        let started = ContinuousClock.now
        let first = await HostLookup.resolves(host, within: .milliseconds(200)) { _ in
            gate.look()
            gate.opened.wait()
            return true
        }
        XCTAssertFalse(first)
        XCTAssertLessThan(started.duration(to: .now), .seconds(5))
        let again = await HostLookup.resolves(host, within: .seconds(30)) { _ in
            gate.look()
            return true
        }
        XCTAssertFalse(again, "A look still running past its time answers at once")
        XCTAssertEqual(gate.looks, 1)
        gate.opened.signal()
        try await waitUntil {
            await HostLookup.resolves(host, within: .seconds(30)) { _ in true }
        }
    }
}
