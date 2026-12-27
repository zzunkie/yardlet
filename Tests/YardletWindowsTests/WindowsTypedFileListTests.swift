import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTypedFileListTests: XCTestCase {
    private let root = URL(filePath: "C:\\work", directoryHint: .isDirectory)

    @MainActor private final class Answers {
        var held: [String: CheckedContinuation<WorkspaceFileSearchResult, Never>] = [:]

        func search(_ query: String) async -> WorkspaceFileSearchResult {
            await withCheckedContinuation { held[query] = $0 }
        }

        func answer(_ query: String, _ matches: [WorkspaceFileMatch]) {
            held.removeValue(forKey: query)?.resume(returning: WorkspaceFileSearchResult(matches: matches))
        }
    }

    private func match(_ path: String) -> WorkspaceFileMatch {
        WorkspaceFileMatch(root: root, relativePath: path, isDirectory: false)
    }

    private func waitUntil(_ isTrue: () -> Bool) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue())
    }

    func testAPressWaitsForTheFilesOfWhatIsTypedNow() async throws {
        let answers = Answers(), search = ComposerFileMentionSearch(patience: .seconds(60))
        var done: [String] = []
        func press() -> Bool {
            search.press(take: { done.append($0.relativePath) }, otherwise: { done.append("send") })
        }
        search.update(query: "a", roots: [], search: answers.search)
        try await waitUntil { answers.held["a"] != nil }
        answers.answer("a", [match("a.swift")])
        try await waitUntil { !search.isSearching }
        XCTAssertEqual(search.highlightedMatch?.relativePath, "a.swift")

        search.update(query: "ab", roots: [], search: answers.search)
        XCTAssertNil(search.highlightedMatch)
        XCTAssertTrue(press())
        XCTAssertTrue(press())
        XCTAssertEqual(done, [])
        try await waitUntil { answers.held["ab"] != nil }
        answers.answer("ab", [match("ab.swift"), match("lab.swift")])
        try await waitUntil { !search.isSearching }
        XCTAssertEqual(done, ["ab.swift"])

        search.update(query: "abz", roots: [], search: answers.search)
        XCTAssertTrue(press())
        try await waitUntil { answers.held["abz"] != nil }
        answers.answer("abz", [])
        try await waitUntil { !search.isSearching }
        XCTAssertEqual(done, ["ab.swift", "send"])
        XCTAssertFalse(press())
    }

    func testAPressIsForgottenWhenMoreIsTypedAndDoesNotWaitForever() async throws {
        let answers = Answers(), search = ComposerFileMentionSearch(patience: .milliseconds(50))
        var done = 0
        func press() -> Bool { search.press(take: { _ in done += 1 }, otherwise: { done += 1 }) }
        search.update(query: "a", roots: [], search: answers.search)
        XCTAssertTrue(press())
        search.update(query: "ab", roots: [], search: answers.search)
        try await waitUntil { answers.held["ab"] != nil }
        answers.answer("ab", [match("ab.swift")])
        try await waitUntil { !search.isSearching }
        XCTAssertEqual(done, 0)

        search.update(query: "abc", roots: [], search: answers.search)
        try await waitUntil { !press() }
        XCTAssertTrue(search.isSearching)
        XCTAssertEqual(done, 0)
        try await waitUntil { answers.held["abc"] != nil }
        answers.answer("abc", [])
        try await waitUntil { !search.isSearching }
        XCTAssertEqual(done, 0)
    }
}
