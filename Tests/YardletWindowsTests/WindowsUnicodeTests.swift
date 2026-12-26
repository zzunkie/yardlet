import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsUnicodeTests: XCTestCase {
    func testAWordIsFoundHoweverItsLettersAreStored() {
        let apart = "한글".decomposedStringWithCanonicalMapping
        XCTAssertEqual(apart.utf16.count, 6)
        let text = "한글 \(apart) cafe\u{301} caf\u{E9}"
        for query in ["한글", apart] {
            let matches = FileMatches(of: query, in: text)
            XCTAssertEqual(matches.starts, [0, 3])
            XCTAssertEqual([matches.range(0), matches.range(1)], [0..<2, 3..<9])
            XCTAssertEqual(matches.indices(in: 0..<3), 0..<1)
            XCTAssertEqual(matches.indices(in: 8..<20), 1..<2)
        }
        for query in ["CAF\u{C9}", "cafe\u{301}"] {
            let matches = FileMatches(of: query, in: text)
            XCTAssertEqual([matches.range(0), matches.range(1)], [10..<15, 16..<20])
        }
        XCTAssertEqual(FileMatches(of: "CAF\u{C9}", in: text, matchCase: true).starts, [])
        XCTAssertEqual(FileMatches(of: "istanbul", in: "\u{130}stanbul").starts, [0])
    }

    func testAStepInAFileNeverStopsInsideALetter() {
        for letter in ["🇰🇷", "👨‍👩‍👧‍👦", "한".decomposedStringWithCanonicalMapping, "e\u{301}", "😀"] {
            let length = letter.utf16.count
            let document = WorkspaceFileDocument(path: "a.txt", text: "a\(letter)b\r\nc")
            let rows = FileRows(document.text, length: document.utf16Length, lineStarts: document.lineStarts)
            XCTAssertEqual(rows.moved(1, by: .right), 1 + length, letter)
            XCTAssertEqual(rows.moved(1 + length, by: .left), 1, letter)
            XCTAssertEqual(rows.moved(4 + length, by: .left), 2 + length, letter)
        }
    }

    func testAWorktreeNeverGetsTheNameOfADevice() {
        for (words, slug) in [("aux", "task-aux"), ("CON", "task-con"), ("com1", "task-com1"), ("console", "console"), ("com10", "com10")] {
            XCTAssertEqual(TaskWorktreeNaming.slug(from: words), slug)
        }
    }

    func testAPageIsFoundByAWordInTheMiddleOfItsTitle() {
        XCTAssertGreaterThan(BrowserAddressRanking.titleTermScore("天気", title: "東京天気予報"), 0)
        XCTAssertGreaterThan(BrowserAddressRanking.titleTermScore("ニュース", title: "今日のニュース"), 0)
        XCTAssertGreaterThan(BrowserAddressRanking.urlTermScore("天気", url: "https://example.com/東京天気".encodedForTest), 0)
        XCTAssertEqual(BrowserAddressRanking.titleTermScore("port", title: "Airports"), 0)
        XCTAssertEqual(BrowserAddressRanking.titleTermScore("port", title: "Port of call"), 8)
    }

    func testAWorktreeFileWithWindowsLineEndsLeadsToItsRepository() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-unicode-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = folder.appending(path: "shop", directoryHint: .isDirectory), tree = folder.appending(path: "tree", directoryHint: .isDirectory)
        let admin = repository.appending(path: ".git/worktrees/tree", directoryHint: .isDirectory)
        for place in [admin, tree] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        try Data("../..\r\n".utf8).write(to: admin.appending(path: "commondir"))
        var expected = FileRepositoryResolver()
        let shop = expected.repository(of: repository.path(percentEncoded: false))
        for end in ["\n", "\r\n"] {
            try Data("gitdir: ../shop/.git/worktrees/tree\(end)".utf8).write(to: tree.appending(path: ".git"))
            var reader = FileRepositoryResolver()
            XCTAssertEqual(reader.repository(of: tree.path(percentEncoded: false)), shop)
        }
    }
}

private extension String {
    var encodedForTest: String { addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? self }
}
