import Foundation
import os
import XCTest
@testable import NativeHarnessClient

final class MailStreamCallsTests: XCTestCase {
    private typealias Finish = @Sendable (Result<Int, Error>) -> Void

    func testRepeatedCompletionReturnsTheFirstResult() async throws {
        let calls = MailStreamCalls()
        let value = try await calls.perform(onCancel: {}) { (finish: @escaping Finish) in
            DispatchQueue.concurrentPerform(iterations: 8) { index in
                finish(.success(index))
            }
            finish(.success(99))
        }
        XCTAssertTrue((0..<8).contains(value))
        let first = try await calls.perform(onCancel: {}) { (finish: @escaping Finish) in
            finish(.success(1))
            finish(.success(2))
            finish(.failure(MailSocketFailure.closed))
        }
        XCTAssertEqual(first, 1)
    }

    func testCloseEndsAPendingCallAndIgnoresTheLateCompletion() async throws {
        let calls = MailStreamCalls()
        let captured = OSAllocatedUnfairLock<Finish?>(initialState: nil)
        let pending = Task {
            try await calls.perform(onCancel: {}) { (finish: @escaping Finish) in
                captured.withLock { $0 = finish }
            }
        }
        try await waitUntil { captured.withLock { $0 != nil } }
        calls.close()
        await XCTAssertThrowsClosed { try await pending.value }
        captured.withLock { $0 }?(.success(7))
        await XCTAssertThrowsClosed {
            try await calls.perform(onCancel: {}) { (_: @escaping Finish) in XCTFail("A closed socket started a call") }
        }
    }

    func testCloseRacingCompletionResumesOnce() async throws {
        for _ in 0..<50 {
            let calls = MailStreamCalls()
            let captured = OSAllocatedUnfairLock<Finish?>(initialState: nil)
            let pending = Task {
                try await calls.perform(onCancel: {}) { (finish: @escaping Finish) in
                    captured.withLock { $0 = finish }
                }
            }
            try await waitUntil { captured.withLock { $0 != nil } }
            let finish = try XCTUnwrap(captured.withLock { $0 })
            DispatchQueue.concurrentPerform(iterations: 4) { index in
                if index % 2 == 0 { calls.close() } else { finish(.success(index)) }
            }
            do {
                let value = try await pending.value
                XCTAssertTrue(value == 1 || value == 3)
            } catch {
                XCTAssertEqual(error as? MailSocketFailure, .closed)
            }
        }
    }

    func testCancellingAWaitingCallClosesTheSocket() async throws {
        let calls = MailStreamCalls()
        let started = OSAllocatedUnfairLock(initialState: false)
        let pending = Task {
            try await calls.perform(onCancel: { calls.close() }) { (_: @escaping Finish) in
                started.withLock { $0 = true }
            }
        }
        try await waitUntil { started.withLock { $0 } }
        pending.cancel()
        await XCTAssertThrowsClosed { try await pending.value }
    }

    private func XCTAssertThrowsClosed<Value>(
        _ body: () async throws -> Value,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await body()
            XCTFail("Expected the call to end as closed", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? MailSocketFailure, .closed, file: file, line: line)
        }
    }
}
