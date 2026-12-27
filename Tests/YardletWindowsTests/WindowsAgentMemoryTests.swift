import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsAgentMemoryTests: XCTestCase {
    private var root = URL(filePath: "/")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "hermes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "profiles/alpha"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var files: HermesMemoryFiles { HermesMemoryFiles(folders: HermesProfileFolders(root: root)) }

    func testAnEditNeverReplacesWhatTheAgentWroteMeanwhile() throws {
        let first = try files.write(.soul, text: "One", replacing: HermesMemoryFiles.absent, profile: "alpha")
        let draft = PersonalAgentMemoryDraft(text: "One, edited", base: first)
        XCTAssertNil(draft.problem(beside: first))
        let second = try files.write(.soul, text: "Two", replacing: first.revision, profile: "alpha")
        XCTAssertEqual(draft.problem(beside: second), .memoryChanged)
        XCTAssertThrowsError(try files.write(draft.base.kind, text: draft.text, replacing: draft.base.revision, profile: "alpha")) {
            XCTAssertEqual($0 as? PersonalAgentFailure, .memoryChanged)
        }
        XCTAssertEqual(try files.read(.soul, profile: "alpha").text, "Two")
        var unreadable = PersonalAgentMemoryFile(kind: .soul, text: "", revision: "")
        unreadable.failure = .memoryRefused
        XCTAssertNil(draft.problem(beside: unreadable))
    }

    func testAFileSavedByNotepadHasNoMarkInItsTextAndKeepsItOnDisk() throws {
        let mark = Data([0xEF, 0xBB, 0xBF])
        let url = root.appending(path: "profiles/alpha/SOUL.md")
        try (mark + Data("차분하게\r\n".utf8)).write(to: url)
        let read = try files.read(.soul, profile: "alpha")
        XCTAssertEqual(Array(read.text.unicodeScalars), Array("차분하게\r\n".unicodeScalars))
        let saved = try files.write(.soul, text: "짧게\r\n", replacing: read.revision, profile: "alpha")
        XCTAssertEqual(try Data(contentsOf: url), mark + Data("짧게\r\n".utf8))
        XCTAssertEqual(try files.read(.soul, profile: "alpha"), saved)
    }

    @MainActor
    func testEachWindowKeepsItsOwnDraftAndAClosedOneLeavesItsDraftBehind() {
        final class Window {}
        let drafts = AgentMemoryDrafts()
        let key = AgentMemoryDrafts.Key(agent: PersonalAgentIdentity(accountID: "a", userID: "local", agentID: "alpha",
                                                                     roomID: "alpha", provider: .hermes), kind: .soul)
        let base = PersonalAgentMemoryFile(kind: .soul, text: "One", revision: "r1")
        let here = PersonalAgentMemoryDraft(text: "Here", base: base), there = PersonalAgentMemoryDraft(text: "There", base: base)
        let left = Window()
        var right: Window? = Window()
        drafts.keep(here, insteadOf: nil, at: key, for: left)
        if let right { drafts.keep(there, insteadOf: nil, at: key, for: right) }
        XCTAssertEqual(drafts.take(key, for: left), here)
        XCTAssertEqual(right.flatMap { drafts.take(key, for: $0) }, there)
        drafts.keep(nil, insteadOf: there, at: key, for: left)
        XCTAssertEqual(drafts.take(key, for: left), here)
        drafts.keep(nil, insteadOf: here, at: key, for: left)
        XCTAssertNil(drafts.take(key, for: left))
        right = nil
        XCTAssertEqual(drafts.take(key, for: left), there)
    }
}
