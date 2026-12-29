import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsFileFinderTests: XCTestCase {
    private typealias Question = WorkspaceFileFinder.Question
    private let many = (0..<4_000).map { "Sources/part\($0 % 40)/File\($0).swift" }

    private func question(_ query: String, in paths: [String]? = nil) -> Question {
        Question(paths: paths ?? many, isLimited: false, query: query)
    }

    private func waitUntil(_ isTrue: () -> Bool) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue())
    }

    func testAFewFilesAnswerAtOnce() {
        let finder = WorkspaceFileFinder(pause: .seconds(60)), few = ["a/One.swift", "b/two.swift"]
        var shown: [[String]] = [], opened: [String] = []
        finder.onAnswer = { shown.append($1) }
        finder.ask(question("", in: few), afterPause: true)
        finder.ask(question("B two", in: few), afterPause: true)
        finder.ask(question("B two", in: few), afterPause: true)
        XCTAssertEqual(shown, [few, ["b/two.swift"]])
        finder.open(question("one", in: few)) { opened.append($0) }
        finder.open(question("none", in: few)) { opened.append($0) }
        XCTAssertEqual(opened, ["a/One.swift"])
    }

    func testAllFilesAreListedAtOnceWithoutWords() {
        XCTAssertTrue(WorkspaceFileFinder.isQuick(question(" ")))
        XCTAssertFalse(WorkspaceFileFinder.isQuick(question("file")))
        XCTAssertFalse(WorkspaceFileFinder.isQuick(question("a b", in: Array(many.prefix(1_000)))), "each word is a look at every path")
        XCTAssertTrue(WorkspaceFileFinder.isQuick(question("a", in: Array(many.prefix(1_000)))))
    }

    func testOnlyTheNewestWordsAreAnsweredAndNothingIsShownBefore() async throws {
        let finder = WorkspaceFileFinder(pause: .milliseconds(30))
        var shown: [Question] = [], found: [String] = []
        finder.onAnswer = {
            shown.append($0)
            found = $1
        }
        finder.ask(question(""))
        for typed in ["f", "fi", "file39", "file399"] { finder.ask(question(typed), afterPause: true) }
        XCTAssertEqual(shown.map(\.query), [""], "the rows stay until the new answer is there")
        try await waitUntil { shown.count > 1 }
        XCTAssertEqual(shown.map(\.query), ["", "file399"])
        XCTAssertEqual(found.count, 11)
        XCTAssertEqual(found, WorkspaceFilesState.matches("file399", in: many))
    }

    func testEnterWaitsForTheAnswerToTheLettersInTheField() async throws {
        let finder = WorkspaceFileFinder(pause: .seconds(60))
        var opened: [String] = []
        finder.ask(question("file12"), afterPause: true)
        finder.open(question("file3999")) { opened.append($0) }
        XCTAssertEqual(opened, [])
        try await waitUntil { !opened.isEmpty }
        XCTAssertEqual(opened, ["Sources/part39/File3999.swift"])

        finder.ask(question("file3998"), afterPause: true)
        finder.open(question("file3998")) { opened.append($0) }
        try await waitUntil { opened.count == 2 }
        XCTAssertEqual(opened.last, "Sources/part38/File3998.swift", "a press ends the pause")
    }

    func testAnotherLetterOrLeavingTakesTheWaitingPressBack() async throws {
        let finder = WorkspaceFileFinder(pause: .zero)
        var opened: [String] = []
        finder.open(question("file1")) { opened.append($0) }
        finder.ask(question("file2"), afterPause: true)
        try await waitUntil { finder.answered?.query == "file2" }
        finder.open(question("file3")) { opened.append($0) }
        finder.forgetPress()
        try await waitUntil { finder.answered?.query == "file3" }
        finder.open(question("file4")) { opened.append($0) }
        finder.stop()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(finder.answered?.query, "file3")
        XCTAssertEqual(opened, [])
    }

    func testGoingBackToTheAnsweredWordsAsksNothing() async throws {
        let finder = WorkspaceFileFinder(pause: .milliseconds(30))
        var answers = 0, opened: [String] = []
        finder.onAnswer = { _, _ in answers += 1 }
        finder.ask(question("file12"))
        try await waitUntil { answers == 1 }
        finder.ask(question("file123"), afterPause: true)
        finder.ask(question("file12"), afterPause: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(answers, 1)
        finder.open(question("file12")) { opened.append($0) }
        XCTAssertEqual(opened, ["Sources/part12/File12.swift"])
    }
}
