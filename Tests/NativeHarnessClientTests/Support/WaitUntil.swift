import Foundation
import XCTest

let testWaitLimit: Duration = .seconds(20)

let testWaitLimitSeconds: TimeInterval = testWaitLimit / .seconds(1)

func waitUntil(
    timeout: Duration = testWaitLimit,
    isolation: isolated (any Actor)? = #isolation,
    message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: () async throws -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if try await condition() { return }
    let detail = message()
    XCTFail("Condition was not met within \(timeout)" + (detail.isEmpty ? "" : ": \(detail)"), file: file, line: line)
}
