import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskHeaderTests: XCTestCase {
    private let site = TaskServerPort(port: 5173, processID: 412, processName: "node.exe")
    private let api = TaskServerPort(port: 8080, processID: 977, processName: "")

    func testANarrowHeaderShowsTheFirstServerThenNone() {
        XCTAssertEqual(HeaderServers.Extent.fitting(900), .all)
        XCTAssertEqual(HeaderServers.Extent.fitting(420), .all)
        XCTAssertEqual(HeaderServers.Extent.fitting(419), .first)
        XCTAssertEqual(HeaderServers.Extent.fitting(320), .first)
        XCTAssertEqual(HeaderServers.Extent.fitting(319), .none)
        XCTAssertEqual(HeaderServers.Extent.fitting(0), .none)
    }

    func testAServerIsNamedByItsAddressAndProcess() {
        XCTAssertEqual(TaskServerWords.line(site), "localhost:5173 · node.exe")
        XCTAssertEqual(TaskServerWords.line(api), "localhost:8080")
        XCTAssertNil(TaskServerWords.others(than: [site]))
        XCTAssertEqual(TaskServerWords.others(than: [site, api]), L10n.format("and %lld more", 1))
        XCTAssertEqual(TaskServerWords.help([site, api]).components(separatedBy: "\n"), [
            "localhost:5173 · node.exe (PID 412)", "localhost:8080 (PID 977)", L10n.string("Opens in this task's browser")
        ])
    }
}
