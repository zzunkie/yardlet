import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsNetworkWatchTests: XCTestCase {
    func testWhetherTheNetworkIsThereIsToldOnceAtTheStart() async throws {
        let watch = NetworkWatch()
        var told: [Bool] = []
        watch.start { told.append($0) }
        watch.start { _ in XCTFail("a second start watches nothing") }
        for _ in 0..<100 where told.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(told, [NetworkWatch.hasRouteOut()])
        watch.stop()
        watch.start { told.append($0) }
        for _ in 0..<100 where told.count == 1 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(told.count, 2)
        watch.stop()
    }
}
