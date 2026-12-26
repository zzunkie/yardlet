import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsCodexChangesTests: XCTestCase {
    private func change(_ id: String, _ paths: [String], status: String = "completed") -> JSONValue {
        .object(["id": .string(id), "type": .string("fileChange"), "status": .string(status),
                 "changes": .array(paths.map { .object(["path": .string($0), "kind": .string("update"), "diff": .string("")]) })])
    }

    private func state(_ turns: [(id: String, items: [JSONValue])]) throws -> CodexTaskState {
        var state = CodexTaskState.empty
        XCTAssertTrue(CodexTaskReducer().applySnapshot(.object([
            "id": .string("thread"), "preview": .string(""), "status": .object(["type": .string("idle")]),
            "turns": .array(turns.map { turn in
                .object(["id": .string(turn.id), "status": .string("completed"), "items": .array(turn.items)])
            })
        ]), to: &state))
        return state
    }

    func testTheKeptListIsTheOneReadFromTheWholeConversation() throws {
        let work = URL(filePath: "C:/work", directoryHint: .isDirectory), other = URL(filePath: "C:/other", directoryHint: .isDirectory)
        let first = change("one", ["Sources/App.swift", #"C:\work\Notes.md"#])
        let states = try [
            state([("a", [first])]),
            state([("a", [first]), ("b", [change("one", ["b.txt"], status: "inProgress")])]),
            state([("a", [first]), ("b", [change("one", ["b.txt", "c.txt"], status: "completed")])]),
            state([("a", [first]), ("b", [change("one", ["b.txt", "c.txt"], status: "declined")])]),
            state([("b", [change("one", ["b.txt"])]), ("a", [first, change("two", ["../out.txt"])])]),
            state([("a", [])])
        ]
        let list = CodexChangeList()
        var counts: [Int] = []
        for state in states + states.reversed() {
            for folder in [work, work, other] {
                let shown = list.changes(from: state, workspaceURL: folder)
                XCTAssertEqual(shown, CodexWorkSurfaceProjection.changes(from: state, workspaceURL: folder))
            }
            counts.append(list.changes(from: state, workspaceURL: work).count)
        }
        XCTAssertEqual(counts.prefix(states.count), [2, 3, 4, 4, 4, 0])
        let shown = list.changes(from: states[4], workspaceURL: work)
        XCTAssertEqual(shown.map(\.id), ["b:one:0", "a:one:0", "a:one:1", "a:two:0"])
        XCTAssertEqual(shown.map(\.isVerified), [true, true, true, false])
    }
}
