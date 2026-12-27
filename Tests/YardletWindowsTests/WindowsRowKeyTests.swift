import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsRowKeyTests: XCTestCase {
    func testARowKeyLeadsBackToItsTaskOrSplit() {
        let id = UUID()
        XCTAssertEqual(SidebarRowKey.item(SidebarRowKey.task(id)), .session(id))
        XCTAssertEqual(SidebarRowKey.item(SidebarRowKey.split(id)), .split(id))
        for item in [WindowItem.session(id), .split(id)] {
            XCTAssertEqual(SidebarRowKey.key(item).flatMap(SidebarRowKey.item), item)
        }
        XCTAssertNotEqual(SidebarRowKey.task(id), SidebarRowKey.split(id))
        XCTAssertEqual(SidebarRowKey.item("task:" + id.uuidString.lowercased()), .session(id))
        XCTAssertNil(SidebarRowKey.key(.home))
    }

    func testARowOfAnotherComputerLeadsBackToItsTask() {
        for host in ["studio", "a|b", "192.0.2.7:4711", ""] {
            let item = WindowItem.remoteTask(RemoteTaskRef(hostID: host, taskID: UUID()))
            XCTAssertEqual(SidebarRowKey.key(item).flatMap { SidebarRowKey.item($0) }, item, host)
        }
        XCTAssertNil(SidebarRowKey.item("remote:studio"))
        XCTAssertNil(SidebarRowKey.item("remote:studio|1"))
    }

    func testAPinnedRowsNumberCountsWhatCanBeOpened() {
        let first = UUID(), second = UUID(), split = UUID(), far = UUID()
        let keys = [SidebarRowKey.task(first), "family:" + first.uuidString, SidebarRowKey.split(split), SidebarRowKey.task(second),
                    SidebarRowKey.remote("studio", far)]
        XCTAssertEqual((0..<6).map { SidebarRowKey.item(at: $0, in: keys) },
                       [.session(first), .split(split), .session(second), .remoteTask(RemoteTaskRef(hostID: "studio", taskID: far)),
                        nil, nil])
        XCTAssertNil(SidebarRowKey.item(at: -1, in: keys))
    }

    func testAnUnknownRowKeyLeadsNowhere() {
        let id = UUID().uuidString
        for key in ["", "task:", "split:", "task:1", "Task:" + id, " task:" + id, id, "family:" + id, "task:split:" + id,
                    "split:task:" + id, "task:가나다"] {
            XCTAssertNil(SidebarRowKey.item(key), key)
        }
    }

    func testTheArrowKeysGoOnFromARowThatLeft() {
        func step(_ row: Int, _ offset: Int, in keys: [String]) -> Int? {
            SidebarRowSteps.target(from: .init(list: 0, row: row), by: offset, in: [keys])?.row
        }
        XCTAssertEqual(step(5, 1, in: ["task:a", "task:b"]), 0)
        XCTAssertEqual(step(5, -1, in: ["task:a", "task:b"]), 1)
        XCTAssertEqual(step(0, 1, in: ["family:x", "task:a", "task:b"]), 1)
        XCTAssertEqual(step(0, -1, in: ["family:x", "task:a", "task:b"]), 2)
        XCTAssertEqual(step(0, 1, in: ["task:a"]), 0)
        XCTAssertEqual(step(0, -1, in: ["task:a"]), 0)
        XCTAssertNil(step(0, 0, in: ["task:a", "task:b"]))
        XCTAssertNil(SidebarRowSteps.target(from: .init(list: 0, row: 0), by: 1, in: []))
    }

    func testAProgramBelongsToWhatStartedIt() {
        func entry(_ id: Int32, _ parent: Int32) -> ProcessTableEntry {
            ProcessTableEntry(processID: id, parentID: parent, startMicroseconds: 0)
        }
        let chain = (100..<130).map { entry($0, $0 + 1) }
        XCTAssertTrue(ClaudeConversationCatalog.isDescendant(100, of: 101, in: chain))
        XCTAssertTrue(ClaudeConversationCatalog.isDescendant(100, of: 116, in: chain))
        XCTAssertFalse(ClaudeConversationCatalog.isDescendant(100, of: 117, in: chain), "a chain is followed for sixteen steps")
        XCTAssertFalse(ClaudeConversationCatalog.isDescendant(116, of: 100, in: chain))
        let circle = [entry(5, 6), entry(6, 7), entry(7, 5)]
        XCTAssertTrue(ClaudeConversationCatalog.isDescendant(5, of: 7, in: circle))
        XCTAssertFalse(ClaudeConversationCatalog.isDescendant(5, of: 9, in: circle))
        let doubled = [entry(7, 8), entry(7, 9), entry(8, 0)]
        XCTAssertTrue(ClaudeConversationCatalog.isDescendant(7, of: 8, in: doubled))
        XCTAssertFalse(ClaudeConversationCatalog.isDescendant(7, of: 9, in: doubled))
        XCTAssertFalse(ClaudeConversationCatalog.isDescendant(1, of: 8, in: []))
    }
}
