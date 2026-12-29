import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsArchivedPageTests: XCTestCase {
    private func archived(_ title: String) -> ArchivedSessionRecord {
        ArchivedSessionRecord(
            session: SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/pages"),
                                   runtimeExecutableURL: URL(filePath: "C:/codex.exe"), title: title),
            archivedAt: nil, isProviderArchived: false)
    }

    private func pages(of records: [ArchivedSessionRecord], lists: (ArchivedSessionRecord) -> Bool = { _ in true })
        throws -> [[UUID]] {
        var found: [[UUID]] = []
        var cursor: String?
        repeat {
            let page = try XCTUnwrap(ArchivedTaskPage(of: records, after: cursor, lists: lists))
            found.append(page.records.map(\.id))
            cursor = page.cursor
        } while cursor != nil
        return found
    }

    func testPagesHoldEveryListedTaskOnce() throws {
        for count in [0, 1, 99, 100, 101, 200, 250] {
            let records = (0..<count).map { archived("\($0)") }
            let found = try pages(of: records)
            XCTAssertEqual(found.flatMap(\.self), records.map(\.id))
            XCTAssertEqual(found.count, max(1, (count + 99) / 100))
        }
        let records = (0..<250).map { archived("\($0)") }
        let hidden = Set(records.enumerated().filter { $0.offset % 2 == 1 || $0.offset > 200 }.map(\.element.id))
        XCTAssertEqual(try pages(of: records) { !hidden.contains($0.id) },
                       [records.map(\.id).filter { !hidden.contains($0) }.prefix(100).map(\.self),
                        records.map(\.id).filter { !hidden.contains($0) }.dropFirst(100).map(\.self)])
    }

    func testALaterPageLooksOnlyAtItsOwnTasks() throws {
        let records = (0..<5_000).map { archived("\($0)") }
        var looked = 0
        let page = try XCTUnwrap(ArchivedTaskPage(of: records, after: records[99].id.uuidString) { _ in
            looked += 1
            return true
        })
        XCTAssertEqual(page.records.map(\.id), records[100..<200].map(\.id))
        XCTAssertEqual(looked, 102)
    }

    func testPagesFitWhenTheArchiveChangesBetweenThem() throws {
        let records = (0..<150).map { archived("\($0)") }
        let first = try XCTUnwrap(ArchivedTaskPage(of: records, after: nil) { _ in true })
        let more = [archived("new")] + records
        XCTAssertEqual(ArchivedTaskPage(of: more, after: first.cursor) { _ in true }?.records.map(\.id),
                       records[100...].map(\.id))
        let fewer = records.filter { $0.id != records[3].id && $0.id != records[120].id }
        XCTAssertEqual(ArchivedTaskPage(of: fewer, after: first.cursor) { _ in true }?.records.map(\.id),
                       records[100...].map(\.id).filter { $0 != records[120].id })
        let without = records.filter { $0.id.uuidString != first.cursor }
        XCTAssertNil(ArchivedTaskPage(of: without, after: first.cursor) { _ in true })
        XCTAssertNil(ArchivedTaskPage(of: records, after: first.cursor) { $0.id.uuidString != first.cursor })
        XCTAssertNil(ArchivedTaskPage(of: records, after: "nothing") { _ in true })
    }
}
