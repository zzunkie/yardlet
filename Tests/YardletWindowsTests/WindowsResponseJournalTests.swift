import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsResponseJournalTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory
    private var journal = DotsResponseJournalFiles(directory: FileManager.default.temporaryDirectory)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 답 \(UUID().uuidString)", directoryHint: .isDirectory)
        journal = DotsResponseJournalFiles(directory: folder)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func key(_ request: String, thread: String = "t", turn: String? = nil) -> DotsResponseKey {
        DotsResponseKey(accountID: "a", userID: "u", roomID: "r", threadID: thread, turnID: turn, requestID: request)
    }

    private var records: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: folder.nativePath).filter { $0 != ".lock" } }
    }

    private func failure(_ body: () throws -> Void) -> DotsResponseJournalFailure? {
        do { try body() } catch { return error as? DotsResponseJournalFailure }
        return nil
    }

    func testTheFirstAcknowledgementStays() throws {
        let first = DotsResponseAcknowledgement(fingerprint: "하나", action: "allow", persist: "always")
        XCTAssertTrue(try journal.claim(key("1")))
        try journal.acknowledge(key("1"), first)
        try journal.acknowledge(key("1"), .init(fingerprint: "둘", action: "deny", persist: nil))
        XCTAssertEqual(try journal.record(for: key("1")), .acknowledged(first))
        XCTAssertFalse(try journal.claim(key("1")))
        XCTAssertEqual(failure { try journal.release(key("1")) }, .missingClaim)
        XCTAssertEqual(try journal.record(for: key("1")), .acknowledged(first))
        XCTAssertEqual(try records.count, 1)
    }

    func testNothingIsAcknowledgedOrReleasedWithoutAClaim() throws {
        let answer = DotsResponseAcknowledgement(fingerprint: "f", action: "allow", persist: nil)
        XCTAssertEqual(failure { try journal.acknowledge(key("1"), answer) }, .missingClaim)
        XCTAssertEqual(failure { try journal.release(key("1")) }, .missingClaim)
        XCTAssertNil(try journal.record(for: key("1")))
        XCTAssertEqual(try records, [])
    }

    func testARecordThatCannotBeReadIsNeverAnsweredAgain() throws {
        XCTAssertTrue(try journal.claim(key("1")))
        let name = try XCTUnwrap(records.first), file = folder.appending(path: name)
        for broken in ["", "{", "[]", #"{"version":2}"#, #"{"version":1,"acknowledgement":{"action":"allow"}}"#] {
            try Data(broken.utf8).write(to: file)
            XCTAssertEqual(failure { _ = try journal.record(for: key("1")) }, .unreadable, broken)
            XCTAssertEqual(failure { _ = try journal.claim(key("1")) }, .unreadable, broken)
            XCTAssertEqual(failure { try journal.release(key("1")) }, .unreadable, broken)
            XCTAssertEqual(try Data(contentsOf: file), Data(broken.utf8))
        }
        XCTAssertTrue(try journal.claim(key("2")), "another request is not held up")
    }

    func testRequestsThatLookAlikeAreKeptApart() throws {
        let keys = [key("1"), key("1", turn: ""), key("1", turn: "null"), key("1\",\"2"), key("2", thread: "t\",\"1"),
                    key("1", thread: "T"), key(" 1"), key("가"), key("\u{1100}\u{1161}\u{0}")]
        for key in keys { XCTAssertTrue(try journal.claim(key), key.serialized) }
        XCTAssertEqual(try records.count, keys.count)
        try journal.release(keys[1])
        XCTAssertEqual(try keys.map { try journal.record(for: $0) == nil }, keys.indices.map { $0 == 1 })
    }

    func testIdsOfAnyLengthStayInTheFolder() throws {
        let keys = [String(repeating: "가😀", count: 5_000), "..\\..\\x", "a/b:c", "CON", ""].map { key($0) }
        for key in keys {
            XCTAssertTrue(try journal.claim(key))
            XCTAssertEqual(try journal.record(for: key), .claimed)
        }
        XCTAssertEqual(try records.count, keys.count)
        XCTAssertTrue(try records.allSatisfy { $0.count == 69 && $0.hasSuffix(".json") })
    }
}
