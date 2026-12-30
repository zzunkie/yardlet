import XCTest
@testable import NativeHarnessClient

final class UnifiedDiffParserTests: XCTestCase {
    func testEmptyDiffIsCleanAndTrailingNewlineIsNotAContextLine() {
        XCTAssertTrue(UnifiedDiffParser().parse("").isEmpty)
        let result = UnifiedDiffParser().parse("diff --git a/a b/a\n@@ -8 +20 @@\n-x\n+y\n")
        XCTAssertEqual(result.lines.count, 4)
        XCTAssertEqual(result.lines[2].oldLine, 8)
        XCTAssertNil(result.lines[2].newLine)
        XCTAssertEqual(result.lines[3].newLine, 20)
        XCTAssertNil(result.lines[3].oldLine)
    }

    func testAChangeOfLineEndsAloneIsNamed() {
        func file(_ lines: String...) -> DiffFile? {
            let head = ["diff --git a/w.js b/w.js", "index 1111111..2222222 100644", "--- a/w.js", "+++ b/w.js", "@@ -1,9 +1,9 @@"]
            return UnifiedDiffParser().parse((head + lines).joined(separator: "\n") + "\n").files.first
        }
        XCTAssertEqual(file("-a\r", "-b\r", "+a", "+b")?.headStatus, L10n.string("Line ends only"))
        XCTAssertEqual(file("-a", "+a\r", " b", "-c", "+c\r")?.changesOnlyLineEnds, true)
        XCTAssertEqual(file("-a\r", "-b\r", "+a", "+c")?.headStatus, L10n.string("Modified"))
        XCTAssertEqual(file("-a\r", " b", "+a")?.changesOnlyLineEnds, false)
        XCTAssertEqual(file("-a", "-b", "+a", "+b")?.changesOnlyLineEnds, false)
        XCTAssertEqual(file("-\u{1100}\u{1161}", "+\u{AC00}")?.changesOnlyLineEnds, false)
        XCTAssertEqual(file("+a\r")?.changesOnlyLineEnds, false)
        XCTAssertEqual(file(" a")?.changesOnlyLineEnds, false)
    }

    func testASubmoduleChangedOnlyInsideIsNotChangeable() {
        func files(_ index: String, _ new: String) -> [String] {
            UnifiedDiffParser().parse("diff --git a/lib b/lib\n\(index)--- a/lib\n+++ b/lib\n@@ -1 +1 @@\n-Subproject commit 0ac850e\n"
                                      + "+Subproject commit \(new)\ndiff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n")
                .changeableFiles.map(\.path)
        }
        XCTAssertEqual(files("", "0ac850e-dirty"), ["a"])
        XCTAssertEqual(files("index 0ac850e..26a1b8e 160000\n", "26a1b8e"), ["lib", "a"])
        XCTAssertEqual(files("index 0ac850e..26a1b8e 160000\n", "26a1b8e-dirty"), ["lib", "a"])
        XCTAssertEqual(files("index 1111111..2222222 100644\n", "0ac850e-dirty"), ["lib", "a"])
    }

    func testASubmoduleAtAnotherCommitCanBeStagedButNotDiscarded() {
        func snapshot(_ index: String, _ old: String?, _ new: String?) -> DiffSnapshot {
            UnifiedDiffParser().parse("diff --git a/lib b/lib\n\(index)\n--- a/lib\n+++ b/lib\n@@ -1 +1 @@\n"
                + (old.map { "-Subproject commit \($0)\n" } ?? "") + (new.map { "+Subproject commit \($0)\n" } ?? ""))
        }
        for new in ["26a1b8e", "26a1b8e-dirty"] {
            let moved = snapshot("index 0ac850e..26a1b8e 160000", "0ac850e", new)
            XCTAssertEqual(moved.changeableFiles.map(\.path), ["lib"])
            XCTAssertTrue(moved.discardableFiles.isEmpty)
        }
        XCTAssertEqual(snapshot("index 1111111..2222222 100644", "0ac850e", "26a1b8e").discardableFiles.map(\.path), ["lib"])
        XCTAssertEqual(snapshot("deleted file mode 160000\nindex 0ac850e..0000000", "0ac850e", nil).discardableFiles.count, 1)
    }

    func testHunksCountBothSidesAndContentPrefixesAreNotFileHeaders() {
        let result = UnifiedDiffParser().parse("""
        diff --git a/a b/a
        --- a/a
        +++ b/a
        @@ -10,3 +30,3 @@
         same
        --- old text
        +++ new text
        \\ No newline at end of file
         same again
        @@ -90 +105 @@
        -last
        +replacement
        """)
        XCTAssertEqual(result.files.first?.path, "a")
        XCTAssertEqual(result.lines[4].oldLine, 10)
        XCTAssertEqual(result.lines[4].newLine, 30)
        XCTAssertEqual(result.lines[5].kind, .deletion)
        XCTAssertEqual(result.lines[6].kind, .addition)
        XCTAssertNil(result.lines[7].oldLine)
        XCTAssertEqual(result.lines[8].oldLine, 12)
        XCTAssertEqual(result.lines[8].newLine, 32)
        XCTAssertEqual(result.lines[10].oldLine, 90)
        XCTAssertEqual(result.lines[11].newLine, 105)
    }

    func testAddedDeletedRenamedBinaryAndQuotedPaths() throws {
        let result = UnifiedDiffParser().parse("""
        diff --git a/new file.txt b/new file.txt
        new file mode 100644
        --- /dev/null
        +++ b/new file.txt
        @@ -0,0 +1 @@
        +new
        diff --git a/gone b/gone
        deleted file mode 100644
        --- a/gone
        +++ /dev/null
        @@ -1 +0,0 @@
        -old
        diff --git a/old b/new
        similarity index 100%
        rename from old
        rename to new
        diff --git "a/line\\nname" "b/line\\nname"
        Binary files "a/line\\nname" and "b/line\\nname" differ
        """, isTruncated: true)
        XCTAssertEqual(result.files.count, 4)
        XCTAssertEqual(result.files[0].path, "new file.txt")
        XCTAssertNil(result.files[0].oldPath)
        XCTAssertNil(result.files[1].newPath)
        XCTAssertEqual(result.files[2].oldPath, "old")
        XCTAssertEqual(result.files[2].newPath, "new")
        XCTAssertEqual(result.files[3].path, "line\nname")
        XCTAssertTrue(result.files[3].isBinary)
        XCTAssertTrue(result.isTruncated)
    }

    func testMalformedHunkDoesNotInventLineNumbers() {
        let result = UnifiedDiffParser().parse("diff --git a/a b/a\n@@ - + @@\n+text")
        XCTAssertNil(result.lines.last?.newLine)
    }

    func testClassifiesUnifiedDiffLines() {
        let snapshot = UnifiedDiffParser().parse(
            """
            diff --git a/file.swift b/file.swift
            --- a/file.swift
            +++ b/file.swift
            @@ -1,2 +1,2 @@
            -old
            +new
             context
            """
        )

        XCTAssertEqual(snapshot.lines.map(\.kind), [
            .fileHeader,
            .fileHeader,
            .fileHeader,
            .hunkHeader,
            .deletion,
            .addition,
            .context
        ])
        XCTAssertEqual(snapshot.fileCount, 1)
        XCTAssertEqual(snapshot.additionCount, 1)
        XCTAssertEqual(snapshot.deletionCount, 1)
    }

    func testLinesOfAFileWithWindowsLineEndsAreReadOneByOne() {
        let diff = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n 가\r\n-나\r\n+다\r\n"
        let result = UnifiedDiffParser().parse(diff)
        XCTAssertEqual(result.lines.map(\.kind), [.fileHeader, .fileHeader, .fileHeader, .hunkHeader, .context, .deletion, .addition])
        XCTAssertEqual(result.lines.last?.newLine, 2)
        XCTAssertEqual(result.lines.last?.text.withoutTrailingReturn, "+다")
        XCTAssertEqual(result.text + "\n", diff, "the return stays part of the line, as Git wrote it")

        let cut = UnifiedDiffParser().parse(diff, byteLimit: diff.utf8.count - 3)
        XCTAssertTrue(cut.isTruncated)
        XCTAssertEqual(cut.lines.last?.text, "-나\r", "a cut diff ends at the last whole line, not at its header")
    }

    func testTextIsSplitAtLineFeedsOnly() {
        XCTAssertEqual("".linesAtLineFeeds, [""])
        XCTAssertEqual("a\r\n\nb\rc\n".linesAtLineFeeds, ["a\r", "", "b\rc", ""])
        XCTAssertEqual("a\r".withoutTrailingReturn, "a")
        XCTAssertEqual("a\r\r".withoutTrailingReturn, "a\r")
        XCTAssertEqual("a\n".withoutTrailingReturn, "a\n")
    }
}
