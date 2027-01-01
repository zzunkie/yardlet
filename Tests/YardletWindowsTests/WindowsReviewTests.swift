import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsReviewTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory
    private let service = GitDiffService()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-검토-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try write("하나\n둘\n셋\n", to: "글 하나.txt")
        try write("one\n", to: "Sources/one.txt")
        try git("add", "--all")
        try git("commit", "-q", "-m", "첫 커밋")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testAFileWithALongPathIsStaged() async throws {
        let folders = Array(repeating: String(repeating: "a", count: 60), count: 5).joined(separator: "/")
        try FileManager.default.createDirectory(at: root.appending(path: folders), withIntermediateDirectories: true)
        try write("새 글\n", to: folders + "/new.txt")
        let unstaged = try await read(.unstaged)
        XCTAssertEqual(unstaged.snapshot.files.map(\.path), [folders + "/new.txt"])
        try await service.mutate(.stage, workspaceURL: root, expected: unstaged.snapshot)
        let staged = try await read(.staged)
        XCTAssertEqual(staged.snapshot.files.map(\.path), [folders + "/new.txt"])
    }

    func testALeftLockFileIsNamedAndLeftAlone() async throws {
        try write("하나\n2\n셋\n", to: "글 하나.txt")
        let unstaged = try await read(.unstaged)
        try write("", to: ".git/index.lock")
        let lock = try XCTUnwrap(unstaged.root).appending(path: ".git/index.lock").nativePath
        do {
            try await service.mutate(.stage, workspaceURL: root, expected: unstaged.snapshot)
            XCTFail("Git must not change an index somebody else has locked")
        } catch {
            XCTAssertEqual(error.localizedDescription, L10n.format(
                "Another Git command is working in this repository, or one that stopped left “%@” behind. If no Git command is running, delete that file, then try again.",
                lock))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: lock))
        XCTAssertNil(GitLeftLock.words(in: "fatal: Unable to create 'C:/a/new.txt': Permission denied"))
    }

    func testAChangeWaitsForAnotherGitCommandToEnd() async throws {
        let lock = root.appending(path: ".git/index.lock")
        for action in [GitMutation.stage, .unstage, .discard] {
            try write("하나\n2\n셋\n", to: "글 하나.txt")
            if action == .unstage { try git("add", "--all") }
            let seen = try await read(action == .unstage ? .staged : .unstaged).snapshot
            XCTAssertEqual(seen.files.map(\.path), ["글 하나.txt"])
            try write("", to: ".git/index.lock")
            let waits = Waits()
            let service = GitDiffService(pause: { _ in
                if await waits.next() == 3 { try FileManager.default.removeItem(at: lock) }
            })
            try await service.mutate(action, workspaceURL: root, expected: seen)
            let count = await waits.count
            XCTAssertEqual(count, 3)
            let left = try await read(.unstaged).snapshot.files.count, staged = try await read(.staged).snapshot.files.count
            XCTAssertEqual([left, staged], action == .stage ? [0, 1] : action == .unstage ? [1, 0] : [0, 0])
            try git("reset", "-q", "--hard")
        }
    }

    func testAChangeMadeByTheOtherGitCommandIsNotTakenForTheReviewedOne() async throws {
        let file = root.appending(path: "글 하나.txt"), lock = root.appending(path: ".git/index.lock")
        try write("하나\n2\n셋\n", to: "글 하나.txt")
        let seen = try await read(.unstaged).snapshot
        try write("", to: ".git/index.lock")
        let service = GitDiffService(pause: { _ in
            try FileManager.default.removeItem(at: lock)
            try Data("하나\n둘\n3\n".utf8).write(to: file)
        })
        do {
            try await service.mutate(.stage, workspaceURL: root, expected: seen)
            XCTFail("What nobody reviewed must not be staged")
        } catch { XCTAssertEqual(error as? GitDiffServiceError, .changedSinceReview) }
        let staged = try await read(.staged).snapshot
        XCTAssertTrue(staged.isEmpty)
    }

    func testWaitingForALockThatStaysEndsAfterTwoSeconds() async throws {
        try write("하나\n2\n셋\n", to: "글 하나.txt")
        let seen = try await read(.unstaged).snapshot
        try write("", to: ".git/index.lock")
        let waits = Waits()
        let service = GitDiffService(pause: { _ in
            _ = await waits.next()
            try await Task.sleep(for: .milliseconds(2_100))
        })
        do {
            try await service.mutate(.stage, workspaceURL: root, expected: seen)
            XCTFail("Git must not change an index somebody else has locked")
        } catch { XCTAssertNotEqual(error as? GitDiffServiceError, .changedSinceReview) }
        let count = await waits.count
        XCTAssertEqual(count, 1)
    }

    func testANewFileTheOtherGitCommandTookIsNotDiscarded() async throws {
        let root = self.root, lock = root.appending(path: ".git/index.lock"), new = root.appending(path: "새 글.txt")
        let commands: [[[String]]] = [
            [["add", "새 글.txt"]],
            [["add", "--all"], ["commit", "-q", "-m", "다른 커밋"]],
            [["config", "core.excludesFile", root.appending(path: ".git/hidden").path]],
        ]
        for (number, commands) in commands.enumerated() {
            for isAnnounced in [true, false] where !(isAnnounced && number == 2) {
                try write("하나\n2\n셋\n", to: "글 하나.txt")
                try write("새 글\n", to: "새 글.txt")
                if isAnnounced { try git("add", "--intent-to-add", "새 글.txt") }
                let seen = try await read(.unstaged).snapshot
                XCTAssertEqual(Set(seen.files.map(\.path)), ["글 하나.txt", "새 글.txt"])
                try write("새 글.txt\n", to: ".git/hidden")
                try write("", to: ".git/index.lock")
                let service = GitDiffService(pause: { _ in
                    try FileManager.default.removeItem(at: lock)
                    try Data("더 새 글\n".utf8).write(to: new)
                    for command in commands { try Self.git(command, in: root) }
                })
                do {
                    try await service.mutate(.discard, workspaceURL: root, expected: seen)
                    XCTFail("A new file that was not reviewed as it is now must stay: \(commands)")
                } catch { XCTAssertEqual(error as? GitDiffServiceError, .changedSinceReview, "\(commands)") }
                XCTAssertEqual(try text(of: "새 글.txt"), "더 새 글\n", "\(commands)")
                XCTAssertEqual(try text(of: "글 하나.txt"), "하나\n2\n셋\n", "\(commands)")
                if number == 2 { try git("config", "--unset", "core.excludesFile") }
                try git("reset", "-q", "--hard", "HEAD")
                try? FileManager.default.removeItem(at: new)
                if number == 1 { try git("reset", "-q", "--hard", "HEAD~1") }
            }
        }
    }

    func testANewFileWrittenWhileTheOthersArePutBackIsNotDiscarded() async throws {
        let new = root.appending(path: "Sources/새 글.txt")
        try write("하나\n2\n셋\n", to: "글 하나.txt")
        try write("새 글\n", to: "Sources/새 글.txt")
        let seen = try await read(.unstaged).snapshot
        do {
            try await service.mutate(.discard, workspaceURL: root, expected: seen) {
                try Data("더 새 글\n".utf8).write(to: new)
            }
            XCTFail("What was written after the review must stay")
        } catch { XCTAssertEqual(error as? GitDiffServiceError, .changedSinceReview) }
        XCTAssertEqual(try text(of: "Sources/새 글.txt"), "더 새 글\n")
        XCTAssertEqual(try text(of: "글 하나.txt"), "하나\n둘\n셋\n")
    }

    private actor Waits {
        private(set) var count = 0

        func next() -> Int {
            count += 1
            return count
        }
    }

    func testACrashOfGitIsShownByItsWholeCode() {
        func words(_ code: Int32, _ message: String) -> String? {
            GitDiffServiceError.commandFailed(code: code, message: message).errorDescription
        }
        XCTAssertEqual(words(Int32(bitPattern: 0xC000_0005), ""),
                       L10n.format("Git failed (%@)", "0xC0000005"))
        XCTAssertEqual(words(3, "odd"), L10n.format("Git failed (%@): %@", "3", "odd"))
    }

    func testCommonGitFailuresAreSaidInTheAppsLanguage() {
        func words(_ message: String) -> String? { GitDiffServiceError.commandFailed(code: 128, message: message).errorDescription }
        XCTAssertEqual(words("fatal: not a git repository (or any of the parent directories): .git"),
                       L10n.string("This folder isn't in a Git repository."))
        XCTAssertEqual(words("fatal: write error: No space left on device"), L10n.string("There isn't enough space on the disk."))
        XCTAssertEqual(words("error: path '글.txt' is unmerged"),
                       L10n.format("“%@” still has conflicts from a merge or rebase. Resolve them, then try again.", "글.txt"))
        let refused = "error: unable to unlink old '글.txt': Permission denied"
        XCTAssertEqual(words(refused),
                       L10n.format("Git may not read or change a file here, or another program has it open: %@", refused))
        let held = "error: unable to unlink old '글.txt': Invalid argument"
        XCTAssertEqual(words(held), L10n.format("Git may not read or change a file here, or another program has it open: %@", held))
        let sshKey = "git@host.test: Permission denied (publickey)."
        XCTAssertEqual(words(sshKey), L10n.format("Git failed (%@): %@", "128", sshKey))
        XCTAssertEqual(words("fatal: bad object"), L10n.format("Git failed (%@): %@", "128", "fatal: bad object"))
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

    func testDiscardLeavesASubmoduleAtAnotherCommitAndSaysSoWhenThereIsNothingElse() async throws {
        try git("init", "-q", "lib")
        for name in ["one", "two"] {
            try write(name, to: "lib/a.txt")
            try git("-C", "lib", "add", "a.txt")
            try git("-C", "lib", "commit", "-q", "-m", name)
            if name == "one" { try git("add", "lib") }
        }
        let alone = try await read(.unstaged)
        XCTAssertEqual(alone.snapshot.files.map(\.path), ["lib"])
        do {
            try await service.mutate(.discard, workspaceURL: root, expected: alone.snapshot)
            XCTFail("a submodule was said to be put back")
        } catch {
            XCTAssertEqual(error as? GitDiffServiceError, .submoduleStays("lib"))
        }
        try write("new\n", to: "Sources/new.txt")
        let both = try await read(.unstaged)
        try await service.mutate(.discard, workspaceURL: root, expected: both.snapshot)
        let rest = try await read(.unstaged)
        XCTAssertEqual(rest.snapshot.files.map(\.path), ["lib"])
    }

    func testStagingAndUnstagingWhatWasReviewed() async throws {
        try write("하나\n2\n셋\n", to: "글 하나.txt")
        try write("새 글\n", to: "새 파일.txt")
        let unstaged = try await read(.unstaged)
        XCTAssertEqual(unstaged.snapshot.files.map(\.path), ["글 하나.txt", "새 파일.txt"])
        XCTAssertEqual(unstaged.snapshot.countsTitle, L10n.format("%d files · +%d −%d", 2, 2, 1))
        XCTAssertEqual(unstaged.root?.nativePath, root.resolvingSymlinksInPath().nativePath)

        try await service.mutate(.stage, workspaceURL: root, expected: unstaged.snapshot)
        let staged = try await read(.staged)
        XCTAssertEqual(staged.snapshot.files.map(\.path).sorted(), ["글 하나.txt", "새 파일.txt"])
        let rest = try await read(.unstaged)
        XCTAssertTrue(rest.snapshot.isEmpty)

        try await service.mutate(.unstage, workspaceURL: root, expected: staged.snapshot)
        let again = try await read(.unstaged)
        XCTAssertEqual(again.snapshot, unstaged.snapshot)
    }

    func testDiscardingPutsFilesBackAndRemovesNewOnes() async throws {
        try write("하나\n", to: "글 하나.txt")
        try write("new\n", to: "Sources/new.txt")
        let seen = try await read(.unstaged)
        try write("later\n", to: "Sources/later.txt")
        do {
            try await service.mutate(.discard, workspaceURL: root, expected: seen.snapshot)
            XCTFail("changes nobody reviewed were discarded")
        } catch {
            XCTAssertEqual(error as? GitDiffServiceError, .changedSinceReview)
        }
        let fresh = try await read(.unstaged)
        try await service.mutate(.discard, workspaceURL: root, expected: fresh.snapshot)
        XCTAssertEqual(try text(of: "글 하나.txt"), "하나\n둘\n셋\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Sources/new.txt").nativePath))
        let rest = try await read(.unstaged)
        XCTAssertTrue(rest.snapshot.isEmpty)
    }

    func testDiscardingNewFilesGitWasToldAboutRemovesThem() async throws {
        try write("new\n", to: "Sources/new.txt")
        try FileManager.default.moveItem(at: root.appending(path: "Sources/one.txt"), to: root.appending(path: "Sources/moved.txt"))
        try git("add", "--intent-to-add", "Sources/new.txt", "Sources/moved.txt")
        let seen = try await read(.unstaged)
        XCTAssertEqual(Set(seen.snapshot.files.map(\.path)), ["Sources/moved.txt", "Sources/new.txt"])
        try await service.mutate(.discard, workspaceURL: root, expected: seen.snapshot)
        XCTAssertEqual(try text(of: "Sources/one.txt"), "one\n")
        for path in ["Sources/new.txt", "Sources/moved.txt"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: path).nativePath), path)
        }
        for scope in [GitDiffScope.unstaged, .staged] {
            let rest = try await read(scope)
            XCTAssertTrue(rest.snapshot.isEmpty, "\(scope)")
        }
    }

    func testAPersonsGitSettingsDoNotChangeWhichFilesAreMeant() async throws {
        try write("/new.txt\n", to: ".gitignore")
        try write("first\n\nlast\n", to: "a/one.txt")
        try git("add", "--all")
        try git("commit", "-q", "-m", "둘째 커밋")
        try write("mine\n", to: "new.txt")
        for setting in ["diff.noprefix", "diff.mnemonicPrefix", "diff.suppressBlankEmpty", "core.splitIndex", "core.ignoreStat"] {
            try git("config", setting, "true")
            try write("changed\n\nlast\n", to: "a/one.txt")
            try write("new\n", to: "a/new.txt")
            let seen = try await read(.unstaged)
            XCTAssertEqual(seen.snapshot.files.map(\.path), ["a/one.txt", "a/new.txt"], setting)
            XCTAssertEqual(seen.snapshot.files.map(\.status), [L10n.string("Modified"), L10n.string("Added")], setting)
            XCTAssertEqual(seen.snapshot.files.first?.lines.last?.newLine, 3, setting)
            XCTAssertEqual(seen.snapshot.files.last?.additionCount, 1, setting)
            try await service.mutate(.discard, workspaceURL: root, expected: seen.snapshot)
            XCTAssertEqual(try text(of: "a/one.txt"), "first\n\nlast\n", setting)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "a/new.txt").nativePath), setting)
            XCTAssertEqual(try text(of: "new.txt"), "mine\n", setting)
            try git("config", "--unset", setting)
        }
    }

    func testUnstagingACopyLeavesTheFileItCameFromAlone() async throws {
        try git("config", "diff.renames", "copies")
        try write("one\ntwo\n", to: "Sources/one.txt")
        try FileManager.default.createDirectory(at: root.appending(path: "part b"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appending(path: "글 하나.txt"), to: root.appending(path: "part b/copy.txt"))
        try write("하나\n둘\n셋\n넷\n", to: "글 하나.txt")
        try git("add", "--all")
        let staged = try await read(.staged)
        let copy = try XCTUnwrap(staged.snapshot.files.first { $0.path == "part b/copy.txt" })
        XCTAssertEqual(copy.oldPath, "글 하나.txt")
        XCTAssertTrue(copy.isCopy)
        XCTAssertEqual(copy.status, L10n.string("Copied file state"))
        XCTAssertEqual(staged.snapshot.files.filter(\.isCopy).count, 1)
        try await service.mutate(.unstage, workspaceURL: root, expected: staged.snapshot)
        let after = try await read(.staged)
        XCTAssertTrue(after.snapshot.isEmpty)
        let unstaged = try await read(.unstaged)
        XCTAssertEqual(Set(unstaged.snapshot.files.map(\.path)), ["글 하나.txt", "Sources/one.txt", "part b/copy.txt"])
    }

    func testAnAnnouncedCopyIsDiscardedWithoutTheFileItCameFrom() async throws {
        try git("config", "diff.renames", "copies")
        try write("하나\n둘\n셋\n넷\n", to: "글 하나.txt")
        try git("add", "--all")
        try write("하나\n둘\n셋\n넷\n다섯\n", to: "글 하나.txt")
        try write("하나\n둘\n셋\n넷\n", to: "copy.txt")
        try git("add", "--intent-to-add", "copy.txt")
        let seen = try await read(.unstaged)
        let copies = DiffSnapshot(lines: seen.snapshot.files.filter(\.isCopy).flatMap(\.lines), isTruncated: false)
        XCTAssertEqual(copies.files.map(\.path), ["copy.txt"])
        try await service.mutate(.discard, workspaceURL: root, expected: seen.snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "copy.txt").nativePath))
        XCTAssertEqual(try text(of: "글 하나.txt"), "하나\n둘\n셋\n넷\n")
    }

    func testEachSectionOfOneFileCanBeChosen() {
        func diff(_ name: String, _ words: String) -> String {
            "diff --git a/\(name) b/\(name)\n--- a/\(name)\n+++ b/\(name)\n@@ -1 +1 @@\n-old\n+\(words)\n"
        }
        let before = UnifiedDiffParser().parse(diff("a.txt", "one") + diff("b.txt", "two") + diff("a.txt", "three"))
        XCTAssertEqual(before.files.map { before.section(of: $0).index }, [0, 0, 1])
        let later = before.section(of: before.files[2])
        XCTAssertEqual(before.file(at: "a.txt", section: later), before.files[2])
        XCTAssertEqual(before.file(at: "a.txt", section: nil), before.files[0])
        XCTAssertEqual(before.file(at: "b.txt", section: later), before.files[1])
        XCTAssertNil(before.file(at: nil, section: later))
        let moved = UnifiedDiffParser().parse(diff("0.txt", "new") + diff("a.txt", "one") + diff("a.txt", "four"))
        XCTAssertEqual(moved.file(at: "a.txt", section: later), moved.files[2])
        let single = UnifiedDiffParser().parse(diff("a.txt", "one"))
        XCTAssertEqual(single.file(at: "a.txt", section: later), single.files[0])
    }

    func testAnUnsavedCommentStaysAsLongAsItsFileIsListed() {
        func snapshot(_ names: [String], isTruncated: Bool = false) -> DiffSnapshot {
            UnifiedDiffParser().parse(names.map { "diff --git a/\($0) b/\($0)\n@@ -1 +1 @@\n-old\n+new\n" }.joined(),
                                      isTruncated: isTruncated)
        }
        func place(_ path: String, _ review: DiffReviewPreferences, index: Int = 0) -> UnsavedReviewComments.Place {
            .init(review, section: DiffFileSection(path: path, index: index))
        }
        let line = DiffComment.Anchor(side: .right, line: 1)
        let comment = DiffComment(path: "a.txt", workspaceRoot: "C:\\work", start: line, end: line, diffHunk: nil, body: "쓰던 글")
        let unstaged = DiffReviewPreferences(), staged = DiffReviewPreferences(scope: .staged)
        var held = UnsavedReviewComments()
        held.keep(comment, at: place("a.txt", unstaged))
        held.drop(missingFrom: snapshot(["a.txt", "b.txt"]), of: unstaged)
        held.drop(missingFrom: snapshot([]), of: staged)
        held.drop(missingFrom: snapshot(["b.txt"], isTruncated: true), of: unstaged)
        XCTAssertNil(held.take(at: place("a.txt", staged)))
        XCTAssertNil(held.take(at: place("a.txt", unstaged, index: 1)))
        XCTAssertEqual(held.take(at: place("a.txt", unstaged)), comment)
        XCTAssertNil(held.take(at: place("a.txt", unstaged)))

        held.keep(comment, at: place("a.txt", unstaged))
        held.drop(missingFrom: snapshot([]), of: unstaged)
        XCTAssertNil(held.take(at: place("a.txt", unstaged)))
        held.keep(comment, at: place("a.txt", unstaged))
        held.keep(nil, at: place("a.txt", unstaged))
        XCTAssertNil(held.take(at: place("a.txt", unstaged)))
        let turn = DiffReviewPreferences(scope: .lastTurn)
        held.keep(comment, at: place("a.txt", turn))
        held.drop(missingFrom: snapshot([]), of: turn)
        XCTAssertEqual(held.take(at: place("a.txt", turn)), comment)
    }

    @MainActor
    func testTwoReviewsOfATaskKeepTheirOwnWords() {
        let line = DiffComment.Anchor(side: .right, line: 1), workspace = TaskWorkspaceState()
        let place = UnsavedReviewComments.Place(.init(), section: DiffFileSection(path: "a.txt", index: 0))
        let one = UUID(), two = UUID(), edited = UUID()
        var first = workspace.openUnsavedReviewComments(in: one)
        first.keep(DiffComment(path: "a.txt", workspaceRoot: "C:\\work", start: line, end: line, diffHunk: nil, body: "쓰던 글"),
                   at: place)
        workspace.keepUnsavedReviewComments(first, of: one)
        var second = workspace.openUnsavedReviewComments(in: two)
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(workspace.unsavedReviewComments, first, "a second review leaves the first one's words")
        second.edits[edited] = "고치던 글"
        workspace.keepUnsavedReviewComments(second, of: two)
        var both = first
        both.add(second)
        XCTAssertEqual(workspace.unsavedReviewComments, both)
        workspace.keepUnsavedReviewComments(.init(), of: two, isClosing: true)
        XCTAssertEqual(workspace.unsavedReviewComments, first)
        workspace.keepUnsavedReviewComments(first, of: one, isClosing: true)
        XCTAssertEqual(workspace.openUnsavedReviewComments(in: two), first)
    }

    @MainActor
    func testACommentBeingWrittenOutlivesTheReviewPanelAndTheApp() throws {
        let line = DiffComment.Anchor(side: .right, line: 1), workspace = TaskWorkspaceState()
        let place = UnsavedReviewComments.Place(.init(), section: DiffFileSection(path: "a.txt", index: 0))
        let other = UnsavedReviewComments.Place(.init(), section: DiffFileSection(path: "b.txt", index: 0))
        func comment(_ body: String) -> DiffComment {
            DiffComment(path: "a.txt", workspaceRoot: "C:\\work", start: line, end: line, diffHunk: nil, body: body)
        }
        var saves = 0
        workspace.onChange = { saves += 1 }
        let edited = UUID(), pane = UUID()
        var first = workspace.openUnsavedReviewComments(in: pane)
        first.keep(comment("쓰던 글"), at: place)
        first.keep(comment("다른 글"), at: other)
        first.edits[edited] = "고치던 글"
        workspace.keepUnsavedReviewComments(first, of: pane)
        workspace.keepUnsavedReviewComments(first, of: pane)
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(workspace.snapshot.unsavedReviewComments, first, "what is being written is saved while the review is open")
        workspace.keepUnsavedReviewComments(first, of: pane, isClosing: true)

        var second = workspace.openUnsavedReviewComments(in: pane)
        XCTAssertEqual(workspace.snapshot.unsavedReviewComments, first)
        XCTAssertEqual(second.take(at: place)?.body, "쓰던 글")
        second.keep(comment("이어 쓴 글"), at: place)
        second.edits[edited] = nil
        workspace.keepUnsavedReviewComments(second, of: pane, isClosing: true)
        XCTAssertEqual(workspace.snapshot.unsavedReviewComments, second)

        let data = try JSONEncoder().encode(workspace.snapshot)
        let restored = TaskWorkspaceState(snapshot: try JSONDecoder().decode(TaskWorkspaceSnapshot.self, from: data))
        var third = restored.openUnsavedReviewComments(in: pane)
        XCTAssertEqual(third.take(at: place)?.body, "이어 쓴 글")
        XCTAssertEqual(third.take(at: other)?.body, "다른 글")
        XCTAssertTrue(third.isEmpty)
        restored.keepUnsavedReviewComments(third, of: pane, isClosing: true)
        XCTAssertNil(restored.snapshot.unsavedReviewComments)
    }

    func testChangesOfAnOlderKoreanFileAreReadable() async throws {
        let one: [UInt8] = [0xC7, 0xCF, 0xB3, 0xAA, 0x0D, 0x0A], two: [UInt8] = [0xB5, 0xD1, 0x0D, 0x0A]
        let three: [UInt8] = [0xBC, 0xC2, 0x0D, 0x0A], folder = root
        func save(_ lines: [[UInt8]], as name: String) throws {
            try Data(lines.joined()).write(to: folder.appending(path: name))
        }
        try git("config", "core.autocrlf", "false")
        try save([one, two], as: "옛 글.csv")
        try git("add", "--all")
        try git("commit", "-q", "-m", "옛 글")
        try save([one, three], as: "옛 글.csv")
        try save([three], as: "새 글.csv")
        try write("하나\n둘\n넷\n", to: "글 하나.txt")
        let changes = try await read(.unstaged).snapshot
        func words(_ path: String) -> [String] {
            changes.files.first { $0.path == path }?.lines.filter { [.addition, .deletion, .context].contains($0.kind) }
                .map(\.text) ?? []
        }
        XCTAssertEqual(words("옛 글.csv"), [" 하나\r", "-둘\r", "+셋\r"])
        XCTAssertEqual(words("새 글.csv"), ["+셋\r"])
        XCTAssertEqual(words("글 하나.txt"), [" 하나", " 둘", "-셋", "+넷"])
        let committed = try await service.fileText(workspaceURL: root, revision: "HEAD", path: "옛 글.csv")
        XCTAssertEqual(committed, "하나\r\n둘\r\n")
        let working = try await service.workingText(root.appending(path: "옛 글.csv"))
        XCTAssertEqual(working, "하나\r\n셋\r\n")
        try await service.mutate(.stage, workspaceURL: root, expected: changes)
        let staged = try await read(.staged).snapshot
        XCTAssertEqual(staged.files.count, 3)
    }

    func testOlderLettersAreReadLineByLine() {
        func read(_ lines: [[UInt8]], isPatch: Bool = true) -> [String] {
            OlderDiffLetters.text(Data(lines.joined(separator: [0x0A])), isPatch: isPatch, onPCWith: 949).components(separatedBy: "\n")
        }
        let head = Array("diff --git a/a.txt b/a.txt".utf8), path = Array("+++ b/글.txt".utf8), hunk = Array("@@ -1 +1 @@".utf8)
        let korean: [UInt8] = [0x2D, 0xB0, 0xA1], accidental: [UInt8] = [0x20, 0xC2, 0xA1], gap: [UInt8] = [0x20, 0xFF, 0x20]
        XCTAssertEqual(read([head, path, hunk, accidental, korean]).suffix(3), ["@@ -1 +1 @@", " 징", "-가"])
        XCTAssertEqual(read([head, path, hunk, korean, Array("+가나".utf8)]).suffix(2), ["-가", "+가나"])
        XCTAssertEqual(read([head, path, hunk, korean, head, path, hunk, accidental]).last, " ¡")
        XCTAssertEqual(read([head, hunk, korean, gap]).suffix(2), ["-가", " \u{FFFD} "])
        XCTAssertEqual(read([head, hunk + [0x20, 0xB0, 0xA1, 0xB0], korean]).suffix(2), ["@@ -1 +1 @@ 가", "-가"])
        let torn = Array(" 가나다".utf8) + [0xEA, 0xB0]
        XCTAssertEqual(read([head, hunk, torn, korean]).suffix(2), [" 가나다\u{FFFD}", "-가"])
        XCTAssertEqual(read([Array("diff -- ".utf8) + korean, accidental], isPatch: false), ["diff -- -가", " 징"])
    }

    func testACopysHeaderNamesBothFiles() {
        let files = UnifiedDiffParser().parse("""
            diff --git a/orig.txt b/part b/copy.txt
            similarity index 100%
            copy from orig.txt
            copy to part b/copy.txt
            diff --git a/one.txt b/one.txt
            --- a/one.txt
            +++ b/one.txt
            @@ -1 +1,2 @@
             one
            +copy from here

            """).files
        XCTAssertEqual(files.map(\.oldPath), ["orig.txt", "one.txt"])
        XCTAssertEqual(files.map(\.newPath), ["part b/copy.txt", "one.txt"])
        XCTAssertEqual(files.map(\.isCopy), [true, false])
    }

    func testAConflictedFileDoesNotRenameTheFileBeforeIt() {
        let read = UnifiedDiffParser().parse("""
            diff --git a/a.bin b/a.bin
            index 111..222 100644
            Binary files a/a.bin and b/a.bin differ
            diff --cc b.txt
            index 2bdf67a,f719efd..0000000
            --- a/b.txt
            +++ b/b.txt
            @@@ -1,1 -1,1 +1,5 @@@
            ++<<<<<<< HEAD
             +three
            ++=======
            + two
            ++>>>>>>> main
            diff --git a/c.txt b/c.txt
            --- a/c.txt
            +++ b/c.txt
            @@ -1 +1 @@
            -a
            +b

            """)
        XCTAssertEqual(read.files.map(\.path), ["a.bin", "c.txt"])
        XCTAssertEqual(read.files.first?.lines.count, 3)
        XCTAssertEqual([read.additionCount, read.deletionCount], [1, 1])
    }

    func testAQuotedNameWithASpaceIsReadWhole() {
        let hangul = #"\352\270\200 \355\225\230\353\202\230.txt"#
        let read = UnifiedDiffParser().parse([
            #"diff --git "a/\#(hangul)" "b/\#(hangul)""#, "index 7898192..422c2b7 100644",
            #"--- "a/\#(hangul)""# + "\t", #"+++ "b/\#(hangul)""# + "\t", "@@ -1 +1,2 @@", " a", "+b",
            #"diff --git "a/say \"hi\".txt" "b/say \"hi\".txt""#, "new file mode 100644", "index 0000000..b680253",
            "--- /dev/null", #"+++ "b/say \"hi\".txt""# + "\t", "@@ -0,0 +1 @@", "+z",
        ].joined(separator: "\n") + "\n")
        XCTAssertEqual(read.files.map(\.newPath), ["글 하나.txt", #"say "hi".txt"#])
        XCTAssertEqual(read.files.map(\.oldPath), ["글 하나.txt", nil])
    }

    func testAConflictedFileIsListedWithItsState() {
        let read = UnifiedDiffParser().parse("""
            * Unmerged path a [1].txt
            diff --git a/a [1].txt b/a [1].txt
            --- a/a [1].txt\t
            +++ b/a [1].txt\t
            @@ -1 +1,3 @@
            +<<<<<<< HEAD
             ours
            +theirs
            * Unmerged path gone.txt
            diff --git a/n.txt b/n.txt
            --- a/n.txt
            +++ b/n.txt
            @@ -1 +1 @@
            -* Unmerged path no.txt
            +n
            * Unmerged path z.txt

            """)
        XCTAssertEqual(read.files.map(\.path), ["a [1].txt", "gone.txt", "n.txt", "z.txt"])
        XCTAssertEqual(read.files.map(\.isConflicted), [true, true, false, true])
        XCTAssertEqual(read.files.map(\.status), ["Merge conflict", "Merge conflict", "Modified", "Merge conflict"].map { L10n.string($0) })
        XCTAssertEqual(read.files.map(\.additionCount), [2, 0, 1, 0])
        XCTAssertEqual(read.files.first?.lines.last?.newLine, 3)
        XCTAssertEqual(read.changeableFiles.map(\.path), ["n.txt"])
    }

    func testAMergeConflictIsShownAndLeftAlone() async throws {
        try git("checkout", "-q", "-b", "other")
        try write("하나\n그쪽\n셋\n", to: "글 하나.txt")
        try git("commit", "-q", "-a", "-m", "그쪽")
        try git("checkout", "-q", "main")
        try write("하나\n이쪽\n셋\n", to: "글 하나.txt")
        try git("commit", "-q", "-a", "-m", "이쪽")
        try git("merge", "-q", "other", fails: true)
        let conflicted = try text(of: "글 하나.txt")
        XCTAssertTrue(conflicted.contains("<<<<<<< "))
        let alone = try await read(.unstaged)
        XCTAssertEqual(alone.snapshot.files.map(\.status), [L10n.string("Merge conflict")])
        XCTAssertTrue(alone.snapshot.changeableFiles.isEmpty)
        let staged = try await read(.staged)
        XCTAssertTrue(staged.snapshot.isEmpty)
        let lookalike = "글 하나.[t]xt"
        for action in [GitMutation.stage, .discard] {
            do {
                try await service.mutate(action, workspaceURL: root, expected: alone.snapshot)
                XCTFail("a conflict was changed")
            } catch {
                XCTAssertEqual(error as? GitDiffServiceError, .changedSinceReview)
            }
            try write("new\n", to: lookalike)
            try write("two\n", to: "Sources/one.txt")
            let both = try await read(.unstaged)
            XCTAssertEqual(Set(both.snapshot.changeableFiles.map(\.path)), [lookalike, "Sources/one.txt"])
            try await service.mutate(action, workspaceURL: root, expected: both.snapshot)
            let rest = try await read(.unstaged)
            XCTAssertEqual(rest.snapshot, alone.snapshot)
            XCTAssertEqual(try text(of: "글 하나.txt"), conflicted)
            try git("--literal-pathspecs", "reset", "-q", "HEAD", "--", "Sources/one.txt", lookalike)
        }
    }

    func testAFileMovedOutOfAConflictLeavesTheConflictAlone() async throws {
        let ours = (1...20).map { "이쪽 \($0)\n" }.joined()
        try git("checkout", "-q", "-b", "other")
        try write("그쪽\n", to: "글 하나.txt")
        try git("commit", "-q", "-a", "-m", "그쪽")
        try git("checkout", "-q", "main")
        try write(ours, to: "글 하나.txt")
        try git("commit", "-q", "-a", "-m", "이쪽")
        try git("merge", "-q", "other", fails: true)
        try FileManager.default.removeItem(at: root.appending(path: "글 하나.txt"))
        try write(ours, to: "moved.txt")
        try git("add", "--intent-to-add", "moved.txt")
        let seen = try await read(.unstaged)
        XCTAssertTrue(seen.snapshot.changeableFiles.contains { $0.oldPath == "글 하나.txt" && $0.newPath == "moved.txt" })
        try await service.mutate(.stage, workspaceURL: root, expected: seen.snapshot)
        let rest = try await read(.unstaged)
        XCTAssertEqual(rest.snapshot.files.map(\.path), ["글 하나.txt"])
        XCTAssertTrue(rest.snapshot.changeableFiles.isEmpty)
        let staged = try await read(.staged)
        XCTAssertEqual(staged.snapshot.files.map(\.path), ["moved.txt"])
    }

    func testHundredsOfNewFilesAreReadAndStagedTogether() async throws {
        let paths = (100..<350).map { "새 폴더/\($0).txt" }
        for path in paths { try write("new\n", to: path) }
        try write("", to: "empty.txt")
        try FileManager.default.createDirectory(at: root.appending(path: "inner"), withIntermediateDirectories: true)
        try git("init", "-q", "inner")
        try write("inner\n", to: "inner/in.txt")
        let seen = try await read(.unstaged)
        XCTAssertFalse(seen.snapshot.isTruncated)
        XCTAssertEqual(seen.snapshot.files.map(\.path).sorted(), (paths + ["empty.txt"]).sorted())
        XCTAssertEqual(Set(seen.snapshot.files.map(\.status)), [L10n.string("Added")])
        XCTAssertEqual(seen.snapshot.additionCount, paths.count)
        let untouched = try await read(.staged)
        XCTAssertTrue(untouched.snapshot.isEmpty)
        try await service.mutate(.stage, workspaceURL: root, expected: seen.snapshot)
        let staged = try await read(.staged)
        XCTAssertEqual(staged.snapshot.fileCount, paths.count + 1)
    }

    func testAFolderInTheFilesPlaceIsNotDiscarded() async throws {
        try write("*.log\n", to: ".gitignore")
        try git("add", "--all")
        try git("commit", "-q", "-m", "둘째 커밋")
        let place = root.appending(path: "Sources/one.txt")
        let outside = FileManager.default.temporaryDirectory.appending(path: "yardlet-밖-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("mine\n".utf8).write(to: outside.appending(path: "kept.log"))
        for isLink in [false, true] {
            try FileManager.default.removeItem(at: place)
            if isLink {
                try FileLinks.make(at: place.nativePath, to: outside.nativePath)
            } else {
                try write("mine\n", to: "Sources/one.txt/kept.log")
            }
            let seen = try await read(.unstaged)
            XCTAssertEqual(seen.snapshot.files.map(\.path), ["Sources/one.txt"])
            do {
                try await service.mutate(.discard, workspaceURL: root, expected: seen.snapshot)
                XCTFail("a folder nobody chose was discarded")
            } catch {
                XCTAssertEqual(error as? GitDiffServiceError, .commandFailed(code: 1, message: "Sources/one.txt is a directory"))
            }
            XCTAssertEqual(try text(of: "Sources/one.txt/kept.log"), "mine\n")
        }
        XCTAssertTrue(FileLinks.remove(at: place.nativePath))
        XCTAssertEqual(try Data(contentsOf: outside.appending(path: "kept.log")), Data("mine\n".utf8))
    }

    func testMoreThanFitsIsCutAtAWholeLine() async throws {
        let line = String(repeating: "x", count: 99) + "\n"
        try write(String(repeating: line, count: 30_000), to: "large.txt")
        let seen = try await read(.unstaged)
        XCTAssertTrue(seen.snapshot.isTruncated)
        XCTAssertEqual(seen.snapshot.files.map(\.path), ["large.txt"])
        XCTAssertGreaterThan(seen.snapshot.additionCount, 20_000)
        XCTAssertEqual(seen.snapshot.lines.last?.text.count, 100)
    }

    func testAChangeThatIsCutSaysThereIsMore() async throws {
        let line = String(repeating: "x", count: 99) + "\n"
        try write(String(repeating: line, count: 200_000), to: "Sources/one.txt")
        try write("new\n", to: "new.txt")
        let seen = try await read(.unstaged)
        XCTAssertTrue(seen.snapshot.isTruncated)
        XCTAssertEqual(seen.snapshot.files.map(\.path), ["Sources/one.txt"])
        let counts = L10n.format("%d file · +%d −%d", 1, seen.snapshot.additionCount, seen.snapshot.deletionCount)
        XCTAssertEqual(seen.snapshot.countsTitle, L10n.format("%@ or more", counts))
        let summary = try await service.changeSummary(workspaceURL: root)
        XCTAssertEqual([summary.changedFiles, summary.additions, summary.untrackedFiles], [1, 200_000, 1])
    }

    func testNewFilesBesideALargeChangeAreCutAtAWholeLine() async throws {
        let line = String(repeating: "가", count: 33) + "\n"
        try write(String(repeating: line, count: 12_000), to: "글 하나.txt")
        try write(String(repeating: line, count: 12_000), to: "large.txt")
        let seen = try await read(.unstaged)
        XCTAssertTrue(seen.snapshot.isTruncated)
        XCTAssertEqual(seen.snapshot.files.map(\.path), ["글 하나.txt", "large.txt"])
        XCTAssertEqual(seen.snapshot.lines.last?.text, "+" + line.dropLast())
        for bytes in 0...9 {
            XCTAssertEqual(UnifiedDiffParser.wholeLines(of: "+가\n+나\n", bytes: bytes), bytes < 5 ? "" : "+가\n", "\(bytes)")
        }
        XCTAssertEqual(UnifiedDiffParser.wholeLines(of: "+가\n+나\n", bytes: 10), "+가\n+나\n")
    }

    func testAChangeInAnotherEncodingLeavesNoRoomForNewFiles() async throws {
        let line = Data(repeating: 0xFF, count: 99) + Data([0x0A])
        try Data(repeatElement(line, count: 15_000).joined()).write(to: root.appending(path: "글 하나.txt"))
        try write("new\n", to: "new.txt")
        let seen = try await read(.unstaged)
        XCTAssertTrue(seen.snapshot.isTruncated)
        XCTAssertEqual(seen.snapshot.files.map(\.path), ["글 하나.txt"])
    }

    func testARepositoryInsideIsNotCountedAsANewFile() async throws {
        try FileManager.default.createDirectory(at: root.appending(path: "inner"), withIntermediateDirectories: true)
        try git("init", "-q", "inner")
        try write("mine\n", to: "inner/file.txt")
        let empty = try await service.changeSummary(workspaceURL: root)
        XCTAssertTrue(empty.isEmpty)
        try write("new\n", to: "new.txt")
        let one = try await service.changeSummary(workspaceURL: root)
        XCTAssertEqual(one.untrackedFiles, 1)
        let seen = try await read(.unstaged)
        XCTAssertEqual(seen.snapshot.files.map(\.path), ["new.txt"])
    }

    func testReadingTheChangesLeavesTheIndexAlone() async throws {
        let later = Date(timeIntervalSinceNow: 100)
        for name in ["seen.bin", "그림 둘.bin"] { try Data([1, 0, 2]).write(to: root.appending(path: name)) }
        try git("add", "--all")
        try git("commit", "-q", "-m", "Pictures")
        for name in ["seen.bin", "그림 둘.bin", "글 하나.txt"] {
            try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: root.appending(path: name).nativePath)
        }
        let index = root.appending(path: ".git/index"), before = try Data(contentsOf: index)
        let summary = try await service.changeSummary(workspaceURL: root)
        XCTAssertTrue(summary.isEmpty)
        for target in [GitDiffTarget.unstaged, .staged] {
            let seen = try await service.load(workspaceURL: root, target: target)
            XCTAssertTrue(seen.isEmpty)
        }
        XCTAssertEqual(try Data(contentsOf: index), before)
    }

    func testDiscardingAFileKeptElsewhereGivesItBackWholeWithoutAsking() async throws {
        let smudge = "cat >/dev/null; echo whole $GIT_TERMINAL_PROMPT $GCM_INTERACTIVE $SSH_ASKPASS_REQUIRE [${GIT_ASKPASS-unset}]"
        try write("*.bin filter=kept\n", to: ".gitattributes")
        try write("pointer\n", to: "picture.bin")
        try git("add", "--all")
        try git("commit", "-q", "-m", "둘째 커밋")
        try git("config", "filter.kept.smudge", smudge)
        try git("config", "filter.kept.required", "true")
        try git("config", "filter.kept.clean", "cat")
        try write("mine\n", to: "picture.bin")
        let seen = try await read(.unstaged)
        XCTAssertEqual(seen.snapshot.files.map(\.path), ["picture.bin"])
        try await service.mutate(.discard, workspaceURL: root, expected: seen.snapshot)
        XCTAssertEqual(try text(of: "picture.bin"), "whole 0 never force []\n")
    }

    func testMissingLargeFilesAndOlderFilesOfTheServerNameTheWayOut() {
        for text in ["error: external filter 'git-lfs filter-process' failed\nfatal: big.bin: smudge filter lfs failed",
                     "fatal: big.bin: clean filter 'lfs' failed"] {
            XCTAssertEqual(GitFailureWords.of(text)?.contains("git lfs pull"), true, text)
        }
        let missing = "fatal: could not fetch 1ef7ac6f03a535fbec192ed3cd74ca7aa5fb7f60 from promisor remote"
        XCTAssertEqual(GitFailureWords.of(missing)?.contains("git fetch"), true)
        XCTAssertNil(GitFailureWords.of("fatal: big.bin: smudge filter kept failed"))
        let full = "error: big.bin: No space left on device\nfatal: big.bin: smudge filter lfs failed"
        XCTAssertEqual(GitFailureWords.of(full), L10n.string("There isn't enough space on the disk."))
    }

    func testAGitThatIsTooOldIsNamed() throws {
        let old = "git: 'restore' is not a git command. See 'git --help'.\n"
        XCTAssertEqual(GitFailureWords.of(old), GitFailureWords.tooOld)
        XCTAssertThrowsError(try TaskWorktreeService.lines(ofPaths: "--path-format=absolute\n.git\n")) {
            XCTAssertEqual($0.localizedDescription, GitFailureWords.tooOld)
        }
        XCTAssertEqual(try TaskWorktreeService.lines(ofPaths: "\nC:/work\nC:/work/.git\n"), ["", "C:/work", "C:/work/.git", ""])
    }

    func testARepositoryThatKeepsItsBranchesElsewhereShowsNone() throws {
        try write("ref: refs/heads/.invalid\n", to: ".git/HEAD")
        XCTAssertNil(GitWorktreeOriginResolver.resolve(workspaceURL: root).branch)
    }

    func testARepositoryOfAnotherUserNamesTheWayIn() {
        let words = """
            fatal: detected dubious ownership in repository at 'C:/work'
            To add an exception for this directory, call:

            \tgit config --global --add safe.directory C:/work

            """
        XCTAssertEqual(GitDiffService.refusal(words), .anotherOwner(allowing: "git config --global --add safe.directory C:/work"))
        XCTAssertEqual(GitDiffService.refusal("fatal: not a git repository"), .notARepository)
    }

    func testManyLongPathsAreChangedInOneGo() async throws {
        let service = GitDiffService(argumentLimit: 60)
        try write("하나\n2\n셋\n", to: "글 하나.txt")
        let paths = (1...8).map { "Sources/[\($0)] 긴 이름의 새 파일.txt" }
        for path in paths { try write("new\n", to: path) }
        let unstaged = try await read(.unstaged)
        XCTAssertEqual(unstaged.snapshot.files.count, 9)
        try await service.mutate(.stage, workspaceURL: root, expected: unstaged.snapshot)
        let staged = try await read(.staged)
        XCTAssertEqual(Set(staged.snapshot.files.map(\.path)), Set(paths + ["글 하나.txt"]))
        try await service.mutate(.unstage, workspaceURL: root, expected: staged.snapshot)
        let again = try await read(.unstaged)
        XCTAssertEqual(again.snapshot, unstaged.snapshot)

        try await service.mutate(.discard, workspaceURL: root, expected: again.snapshot)
        XCTAssertEqual(try text(of: "글 하나.txt"), "하나\n둘\n셋\n")
        let rest = try await read(.unstaged)
        XCTAssertTrue(rest.snapshot.isEmpty)
    }

    @MainActor
    func testTheCommitsAreListedEvenWhenTheChosenOneCannotBeRead() async throws {
        let commit = GitCommitSummary(id: "0123", shortID: "01", subject: "첫 커밋", date: Date(timeIntervalSince1970: 0))
        let seen = Seen()
        do {
            _ = try await DiffReviewReading.read(DiffReviewPreferences(scope: .commit), in: root,
                                                 using: UnreadableCommits(commits: [commit])) { seen.commits = $0 }
            XCTFail("a commit that can't be read was shown")
        } catch {
            XCTAssertEqual(error as? GitDiffServiceError, .timedOut)
        }
        XCTAssertEqual(seen.commits, [commit])
    }

    @MainActor
    private final class Seen {
        var commits: [GitCommitSummary] = []
    }

    private struct UnreadableCommits: GitDiffReading {
        let commits: [GitCommitSummary]
        let isRemote = false
        let mutationUnavailableReason: String? = nil

        func repositories(containing roots: [URL]) async throws -> [URL] { roots }
        func load(workspaceURL: URL, target: GitDiffTarget) async throws -> DiffSnapshot { throw GitDiffServiceError.timedOut }
        func recentCommits(workspaceURL: URL, limit: Int) async throws -> [GitCommitSummary] { commits }
        func baseBranch(workspaceURL: URL) async throws -> GitBaseBranch { .missing }
        func repositoryRoot(workspaceURL: URL) async throws -> URL { workspaceURL }
        func fileText(workspaceURL: URL, revision: String, path: String) async throws -> String? { nil }
        func workingText(_ url: URL) async throws -> String? { nil }
        func mutate(_ action: GitMutation, workspaceURL: URL, expected: DiffSnapshot) async throws {}
    }

    func testTheOnlyRepositoryAmongTheFoldersIsReviewed() async throws {
        let plain = root.deletingLastPathComponent().appending(path: "yardlet-plain-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        try write("one\ntwo\n", to: "Sources/one.txt")
        let found = try await service.repositories(containing: [plain, root])
        XCTAssertEqual(found.count, 1)
        var review = DiffReviewPreferences()
        let repository = review.resolveRepository(among: found, workspaceURL: plain)
        XCTAssertEqual(repository, found.first)
        let read = try await DiffReviewReading.read(review, in: repository, using: service)
        XCTAssertEqual(read.snapshot.files.map(\.path), ["Sources/one.txt"])
        XCTAssertEqual(review.resolveRepository(among: [], workspaceURL: plain), plain)
    }

    func testCommitsAndTheBranch() async throws {
        let onBase = try await read(.branch)
        XCTAssertEqual(onBase.emptyTitle, L10n.string("On the base branch"))
        try git("switch", "-q", "-c", "work")
        try write("one\ntwo\n", to: "Sources/one.txt")
        try git("commit", "-q", "-a", "-m", "Add two")
        let branch = try await read(.branch)
        XCTAssertEqual(branch.snapshot.files.map(\.path), ["Sources/one.txt"])

        let latest = try await read(.commit)
        XCTAssertEqual(latest.commits?.map(\.subject), ["Add two", "첫 커밋"])
        XCTAssertEqual(latest.snapshot.files.map(\.path), ["Sources/one.txt"])
        XCTAssertNil(latest.commit)
        let first = try await read(.commit, commit: latest.commits?.last?.id)
        XCTAssertEqual(first.snapshot.files.map(\.status), [L10n.string("Added"), L10n.string("Added")])
        XCTAssertEqual(first.commit, latest.commits?.last?.id)
        let gone = try await read(.commit, commit: "0123")
        XCTAssertNil(gone.commit)
        XCTAssertEqual(gone.snapshot, latest.snapshot)
    }

    func testTheScopesAreOfferedOnlyWhereOneOfThemCanBeShown() {
        func shows(_ isConnected: Bool, _ isNotRepository: Bool, _ offersLastTurn: Bool) -> Bool {
            DiffReviewPane.showsBar(isConnected: isConnected, isNotRepository: isNotRepository, offersLastTurn: offersLastTurn)
        }
        XCTAssertTrue(shows(true, false, false))
        XCTAssertFalse(shows(true, true, false))
        XCTAssertTrue(shows(true, true, true))
        XCTAssertFalse(shows(false, false, true))
    }

    func testTheLastTurn() async {
        let none = await DiffReviewReading.lastTurn(nil)
        XCTAssertEqual(none.emptyTitle, L10n.string("No turns yet"))
        let text = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-a\n+b\n"
        let read = await DiffReviewReading.lastTurn(CodexLastTurnDiff(turnID: "1", text: text, isRunning: false))
        XCTAssertNil(read.emptyTitle)
        XCTAssertEqual(read.snapshot.files.map(\.path), ["a.txt"])
        XCTAssertFalse(read.snapshot.isTruncated)
    }

    func testMarkdownIsRenderedFromFilesWithWindowsLineEnds() async throws {
        try write("# 제목\r\n\r\n첫 문단\r\n\r\n끝\r\n", to: "글.md")
        try git("add", "글.md")
        try git("commit", "-q", "-m", "글")
        try write("# 제목\r\n\r\n고친 문단\r\n\r\n끝\r\n", to: "글.md")
        for scope in [GitDiffScope.unstaged, .staged, .commit] {
            if scope == .staged { try git("add", "글.md") }
            if scope == .commit { try git("commit", "-q", "-m", "고침") }
            let read = try await read(scope)
            let file = try XCTUnwrap(read.snapshot.files.first { $0.path == "글.md" })
            let place = MarkdownReviewDiff.Place(scope: scope, target: read.target, repository: root, root: root)
            let outcome = await MarkdownReviewDiff.outcome(of: file, sections: [file], at: place, using: service)
            guard case let .rows(rows) = outcome else { return XCTFail("\(scope): \(outcome)") }
            let changes = rows.compactMap { row -> String? in
                if case let .block(block) = row, block.change != .unchanged { "\(block.change) \(block.source)" } else { nil }
            }
            XCTAssertEqual(changes, ["removed 첫 문단", "added 고친 문단"], "\(scope)")
        }
    }

    func testADiffsFileOnAnotherComputerHasNoPlace() {
        let workspace = FileManager.default.temporaryDirectory.appending(path: "review", directoryHint: .isDirectory)
        func place(_ path: String) -> URL? {
            DiffFile(id: 0, oldPath: nil, newPath: path, lines: []).url(in: workspace)
        }
        XCTAssertNil(place("//server/share/a.txt"))
        XCTAssertNil(place("\\\\server\\share\\a.txt"))
        XCTAssertEqual(place("Sources/a.swift")?.nativePath, workspace.appending(path: "Sources/a.swift").nativePath)
    }

    func testLinesAreDrawnInBlocksWithRoomForComments() {
        typealias Rows = DiffLineRows
        XCTAssertEqual(Rows.rows(count: 0, cardsAfter: [0]), [])
        XCTAssertEqual(Rows.rows(count: 130, cardsAfter: []), [.lines(0..<60), .lines(60..<120), .lines(120..<130)])
        XCTAssertEqual(Rows.rows(count: 70, cardsAfter: [69, 2, 70]),
                       [.lines(0..<3), .cards(after: 2), .lines(3..<60), .lines(60..<70), .cards(after: 69)])
        XCTAssertEqual(Rows.rows(count: 2, cardsAfter: [-1]), [.cards(after: -1), .lines(0..<2)])
        XCTAssertEqual(Rows.rows(count: 0, cardsAfter: [-1]), [.cards(after: -1)])
    }

    func testACommentSplitsOnlyTheBlockOfItsLine() {
        func blocks(_ cards: Set<Int>) -> Set<Range<Int>> {
            Set(DiffLineRows.rows(count: 20_000, cardsAfter: cards).compactMap { if case let .lines(range) = $0 { range } else { nil } })
        }
        let plain = blocks([])
        XCTAssertEqual(plain.count, 334)
        XCTAssertEqual(blocks([10_000]).subtracting(plain), [9_960..<10_001, 10_001..<10_020])
        XCTAssertEqual(plain.subtracting(blocks([10_000])), [9_960..<10_020])
        XCTAssertEqual(blocks([10_019]), plain)
        XCTAssertEqual(blocks([5, 10_000]).subtracting(blocks([10_000])), [0..<6, 6..<60])
    }

    func testALongPathLosesItsMiddleAndKeepsItsFile() {
        XCTAssertEqual(DiffFileList.shortened("Sources/App/a.swift", to: 40), "Sources/App/a.swift")
        XCTAssertEqual(DiffFileList.shortened("Sources/NativeHarnessClient/WinUI/WorkspaceFilesPane.swift", to: 40),
                       "Sources/Native…/WorkspaceFilesPane.swift")
        XCTAssertEqual(DiffFileList.shortened("문서/보고서/아주 긴 이름의 파일.md", to: 26), "문…/아주 긴 이름의 파일.md")
        XCTAssertEqual(DiffFileList.shortened("a/" + String(repeating: "b", count: 50), to: 40),
                       "…/" + String(repeating: "b", count: 50))
        XCTAssertEqual(DiffFileList.shortened(String(repeating: "b", count: 50), to: 40), String(repeating: "b", count: 50))
    }

    func testEveryLineOfTheDiffStaysOneLineOnScreen() {
        XCTAssertEqual(DiffLineRows.shown("+plain\r"), "+plain")
        XCTAssertEqual(DiffLineRows.shown("+a\rb\u{0B}c\u{0C}d\u{85}e\u{2028}f\u{2029}g\r"), "+a↵b↵c↵d↵e↵f↵g")
        XCTAssertEqual(DiffLineRows.shown("+" + String(repeating: "가", count: 6_000)).count, 5_001)
    }

    func testACommentBeingWrittenKeepsItsPlaceWhileTheDiffChanges() throws {
        func file(_ text: String) throws -> DiffFile {
            try XCTUnwrap(UnifiedDiffParser().parse(text).files.first { $0.path == "a.txt" })
        }
        let before = try file(Self.diff), lines = before.shownLines
        let chosen = DiffLineSelection(anchor: lines[3].id, extent: lines[4].id)
        let draft = try XCTUnwrap(before.comment(from: chosen.anchor, to: chosen.extent, workspaceRoot: "C:\\shop", body: ""))
        XCTAssertEqual(before.selection(showing: draft), chosen)

        let other = "diff --git a/0.txt b/0.txt\n--- a/0.txt\n+++ b/0.txt\n@@ -1 +1 @@\n-a\n+b\n"
        let moved = try file(other + Self.diff)
        XCTAssertEqual(moved.step(from: before), 6)
        XCTAssertEqual(moved.selection(showing: draft), chosen.moved(by: 6))
        XCTAssertEqual(moved.lineID(nearest: draft), lines[4].id + 6)

        let shorter = try file(Self.diff.replacingOccurrences(of: "+셋\n", with: ""))
        XCTAssertNil(shorter.step(from: before))
        XCTAssertEqual(shorter.lineID(nearest: draft), shorter.shownLines.last?.id)
        let without = try file("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -9 +9 @@\n-a\n+b\n")
        XCTAssertNil(without.selection(showing: draft))
        XCTAssertNil(without.lineID(nearest: draft))
    }

    func testNeighbouringLinesOfOneKindShareTheirTint() throws {
        let file = try XCTUnwrap(UnifiedDiffParser().parse(Self.diff).files.first)
        let lines = file.shownLines
        let stretches = DiffLineRows.stretches(of: lines, in: 0..<lines.count)
        XCTAssertEqual(stretches.map(\.kind), [.hunkHeader, .context, .deletion, .addition, .context])
        XCTAssertEqual(stretches.map(\.lines), [0..<1, 1..<2, 2..<3, 3..<5, 5..<6])
    }

    func testTheBlockBeingReadIsFoundAgainWhenTheFileChanges() {
        func rows(_ old: String, _ new: String) -> [MarkdownReviewDiff.Row] { MarkdownReviewDiff.rows(old: old, new: new) }
        let start = "one\n\ntwo\n\nthree\n\nfour\n\nfive\n\nsix\n"
        let old = rows(start, start.replacingOccurrences(of: "five", with: "five more"))
        let above = rows(start, "zero\n\n" + start.replacingOccurrences(of: "five", with: "five more"))
        func words(_ row: MarkdownReviewDiff.Row) -> String {
            switch row {
            case let .block(block): "\(block.change) \(block.source)"
            case let .unchanged(_, blocks): blocks.map(\.source).joined()
            }
        }
        for index in old.indices where words(old[index]).contains("five") || words(old[index]).contains("six") {
            let found = MarkdownReviewPage.index(of: index, in: old, among: above)
            XCTAssertEqual(found.map { words(above[$0]) }, words(old[index]))
        }
        XCTAssertEqual(old.indices.map { MarkdownReviewPage.index(of: $0, in: old, among: old) }, old.indices.map { $0 })
        let cut = Array(old.prefix(2))
        XCTAssertEqual(MarkdownReviewPage.index(of: old.count - 1, in: old, among: cut), 1)
        XCTAssertNil(MarkdownReviewPage.index(of: 0, in: old, among: []))
        XCTAssertNil(MarkdownReviewPage.index(of: old.count, in: old, among: old))
    }

    func testTheLineBeingReadIsFoundAgainWhenTheFileChanges() {
        func line(_ id: Int, _ kind: DiffLineKind, _ text: String, old: Int? = nil, new: Int? = nil) -> DiffLine {
            DiffLine(id: id, kind: kind, text: text, oldLine: old, newLine: new)
        }
        let old = [line(0, .hunkHeader, "@@ -1,4 +1,4 @@"), line(1, .context, " {", old: 1, new: 1),
                   line(2, .deletion, "-a", old: 2), line(3, .addition, "+b", new: 2),
                   line(4, .context, " {", old: 3, new: 3), line(5, .context, " }", old: 4, new: 4)]
        var above = old
        above.replaceSubrange(0..<1, with: [line(0, .hunkHeader, "@@ -1,4 +1,6 @@"), line(1, .addition, "+x", new: 1),
                                            line(2, .addition, "+y", new: 2)])
        for index in 1..<old.count { XCTAssertEqual(DiffLineRows.index(of: index, in: old, among: above), index + 2) }
        XCTAssertEqual(DiffLineRows.index(of: 0, in: old, among: above), 0)

        var below = old
        below.insert(line(9, .addition, "+z", new: 5), at: 5)
        XCTAssertEqual((0..<5).map { DiffLineRows.index(of: $0, in: old, among: below) }, [0, 1, 2, 3, 4])
        XCTAssertEqual(DiffLineRows.index(of: 5, in: old, among: below), 6)

        let changed = [old[0], old[1], line(2, .context, " a", old: 2, new: 2), line(3, .addition, "+q", new: 3), old[4]]
        XCTAssertEqual(DiffLineRows.index(of: 2, in: old, among: changed), 2)
        XCTAssertEqual(DiffLineRows.index(of: 3, in: old, among: changed), 2)
        XCTAssertNil(DiffLineRows.index(of: 0, in: old, among: []))
        XCTAssertNil(DiffLineRows.index(of: 6, in: old, among: old))
    }

    func testChoosingLinesAndCommentingOnThem() throws {
        let file = try XCTUnwrap(UnifiedDiffParser().parse(Self.diff).files.first)
        let lines = file.shownLines
        let first = DiffLineSelection.choosing(lines[3].id, extending: false, from: nil)
        XCTAssertEqual(first, DiffLineSelection(line: lines[3].id))
        XCTAssertNil(DiffLineSelection.choosing(lines[3].id, extending: false, from: first))
        let both = try XCTUnwrap(DiffLineSelection.choosing(lines[4].id, extending: true, from: first))
        XCTAssertEqual(file.code(from: both.anchor, to: both.extent), "둘\n셋")
        let comment = try XCTUnwrap(file.comment(from: both.anchor, to: both.extent, workspaceRoot: "C:\\shop", body: "왜?"))
        XCTAssertEqual(comment.linesLabel, "2-3")
        XCTAssertEqual(file.lineIDs(showing: [comment], under: "C:\\shop"), [lines[4].id: [comment]])
        XCTAssertEqual(file.lineIDs(showing: [comment], under: "C:\\other"), [:])
        XCTAssertEqual(DiffComment.help([comment]), "a.txt:2-3 — 왜?")
    }

    private static let diff = """
        diff --git a/a.txt b/a.txt
        index 111..222 100644
        --- a/a.txt
        +++ b/a.txt
        @@ -1,3 +1,4 @@
         하나
        -2
        +둘
        +셋
         넷

        """

    private func read(_ scope: GitDiffScope, commit: String? = nil) async throws -> DiffReviewReading {
        var review = DiffReviewPreferences(scope: scope)
        review.commit = commit
        return try await DiffReviewReading.read(review, in: root, using: service)
    }

    private func write(_ text: String, to path: String) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func text(of path: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appending(path: path)), as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }

    private func git(_ arguments: String..., fails: Bool = false) throws {
        try Self.git(arguments, in: root, fails: fails)
    }

    private static func git(_ arguments: [String], in root: URL, fails: Bool = false) throws {
        let process = Process()
        process.executableURL = GitExecutableLocator.preferredURL()
        process.arguments = ["-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = root
        process.environment = ProcessInfo.processInfo.environment.merging([
            "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.test",
            "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.test",
        ]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus != 0, fails, arguments.joined(separator: " "))
    }

    func testAPanelThatFollowsKeepsItsFileWhenItsListHasNotTheOther() {
        var mine = DiffReviewPreferences(), other = DiffReviewPreferences()
        mine.selectedPath = "b"
        other.selectedPath = "c"
        other.rendersMarkdown = true
        XCTAssertEqual(mine.following(other, files: ["a", "b", "c"]), other)
        XCTAssertEqual(mine.following(other, files: []), other)
        let kept = mine.following(other, files: ["a", "b"])
        XCTAssertEqual(kept.selectedPath, "b")
        XCTAssertEqual(kept.rendersMarkdown, true)
        other.scope = .staged
        other.selectedPath = "d"
        XCTAssertEqual(mine.following(other, files: ["a", "b"]), other)
    }

    func testAPanelWhoseNewListHasTheFileOfTheOtherTakesIt() {
        var mine = DiffReviewPreferences(), other = DiffReviewPreferences()
        mine.selectedPath = "p"
        other.selectedPath = "q"
        XCTAssertEqual(mine.fileToTake(from: other, files: ["f", "q"]), "q")
        XCTAssertEqual(mine.fileToTake(from: other, files: ["f", "p", "q"]), "q")
        XCTAssertNil(mine.fileToTake(from: other, files: ["f", "p"]))
        XCTAssertNil(mine.fileToTake(from: mine, files: ["f", "p"]))
        other.scope = .staged
        XCTAssertNil(mine.fileToTake(from: other, files: ["f", "q"]))
    }
}
