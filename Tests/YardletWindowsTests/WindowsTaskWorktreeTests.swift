import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsTaskWorktreeTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory
    private var service: TaskWorktreeService!

    private static let environment = [
        "GIT_CONFIG_GLOBAL": "NUL", "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.test",
        "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.test",
    ]

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-worktree-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        service = TaskWorktreeService(
            layout: TaskWorktreeLayout(rootURL: root.appending(path: "worktrees", directoryHint: .isDirectory)),
            environment: Self.environment)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func git(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = GitExecutableLocator.preferredURL()
        process.arguments = ["-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = folder
        process.environment = ProcessInfo.processInfo.environment.merging(Self.environment) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
    }

    private func write(_ text: String, to path: String, in folder: URL) throws {
        try Data(text.utf8).write(to: folder.appending(path: path))
    }

    private func repository(named name: String = "가게 앱") throws -> URL {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "앱"), withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: folder)
        try write("seed\n", to: "README.md", in: folder)
        try write("app\n", to: "앱/main.txt", in: folder)
        try git(["add", "-A"], in: folder)
        try git(["commit", "-q", "-m", "Seed"], in: folder)
        return folder
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.nativePath) }

    func testATasksWorktreeIsMadeClearedAwayAndMadeAgain() async throws {
        let repository = try repository()
        let worktree = try await service.create(from: repository.appending(path: "앱"), prompt: "Fix the login")
        XCTAssertEqual(worktree.branch, "yardlet/fix-the-login")
        XCTAssertTrue(exists(worktree.workspaceURL.appending(path: "main.txt")))
        XCTAssertTrue(GitWorktreeOriginResolver.isInRepository(worktree.workspaceURL))

        let removed = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
        XCTAssertEqual(removed, .removed)
        XCTAssertFalse(exists(worktree.worktreeURL))

        let recovery = await service.folderRecovery(workspaceURL: worktree.workspaceURL, repositoryURL: repository,
                                                    branch: worktree.branch, worktreeName: nil)
        XCTAssertEqual(recovery, .worktree(worktree.branch))
        let restored = await service.restore(workspaceURL: worktree.workspaceURL, repositoryURL: repository,
                                             branch: worktree.branch)
        XCTAssertEqual(restored, .recreated)
        XCTAssertTrue(exists(worktree.workspaceURL.appending(path: "main.txt")))
    }

    private func branches(in repository: URL) throws -> Set<String> {
        let folder = repository.appending(path: ".git/refs/heads/yardlet")
        return Set((try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath)) ?? [])
    }

    func testTwoTasksOfOneNameAtTheSameMomentGetTwoWorktrees() async throws {
        let repository = try repository()
        let service = try XCTUnwrap(service)
        async let first = service.create(from: repository, prompt: "Fix the login")
        async let second = service.create(from: repository, prompt: "Fix the login")
        let made = try await [first, second]
        XCTAssertEqual(Set(made.map(\.branch)), ["yardlet/fix-the-login", "yardlet/fix-the-login-2"])
        XCTAssertEqual(try branches(in: repository), ["fix-the-login", "fix-the-login-2"])
        for worktree in made { XCTAssertTrue(exists(worktree.worktreeURL.appending(path: "README.md"))) }
    }

    func testAStartThatFailsTakesAwayOnlyWhatItMade() async throws {
        let repository = try repository()
        let uncommitted = repository.appending(path: "uncommitted", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: uncommitted, withIntermediateDirectories: true)
        let layout = TaskWorktreeLayout(rootURL: root.appending(path: "worktrees", directoryHint: .isDirectory))
        let copies = (0..<2).map { _ in TaskWorktreeService(layout: layout, environment: Self.environment) }
        let (made, refused) = await withTaskGroup(of: Result<TaskWorktree, any Error>.self) { group in
            for copy in copies {
                for folder in [uncommitted, repository] {
                    group.addTask {
                        do { return .success(try await copy.create(from: folder, prompt: "Fix the login")) } catch { return .failure(error) }
                    }
                }
            }
            return await group.reduce(into: ([TaskWorktree](), [String]())) { all, result in
                switch result {
                case let .success(worktree): all.0.append(worktree)
                case let .failure(error): all.1.append(error.localizedDescription)
                }
            }
        }
        XCTAssertEqual(made.count, 2, refused.joined(separator: " | "))
        XCTAssertEqual(Set(made.map(\.branch)).count, 2)
        XCTAssertEqual(try branches(in: repository), Set(made.map(\.worktreeURL.lastPathComponent)))
        for worktree in made { XCTAssertTrue(exists(worktree.worktreeURL.appending(path: "README.md"))) }
        let folder = try XCTUnwrap(made.first).worktreeURL.deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath).count, 2)
    }

    func testAFailedStartLeavesAnEarlierWorktreeAndBranchAlone() async throws {
        let repository = try repository()
        let uncommitted = repository.appending(path: "uncommitted", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: uncommitted, withIntermediateDirectories: true)
        let earlier = try await service.create(from: repository, prompt: "Fix the login")
        try git(["branch", "yardlet/fix-the-login-2"], in: repository)
        do {
            _ = try await service.create(from: uncommitted, prompt: "Fix the login")
            XCTFail("The worktree doesn't have the folder")
        } catch { XCTAssertEqual(error as? TaskWorktreeError, .missingFolder("uncommitted")) }
        XCTAssertTrue(exists(earlier.worktreeURL.appending(path: "README.md")))
        XCTAssertEqual(try branches(in: repository), ["fix-the-login", "fix-the-login-2"])
        let folder = earlier.worktreeURL.deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), ["fix-the-login"])
    }

    func testABranchThatIsInTheWayIsNamedAndNothingIsLeft() async throws {
        let repository = try repository()
        try git(["branch", "yardlet"], in: repository)
        do {
            _ = try await service.create(from: repository, prompt: "Fix the login")
            XCTFail("Git keeps no branch below another one")
        } catch let TaskWorktreeError.gitFailed(message) {
            XCTAssertTrue(message.contains("refs/heads/yardlet"), message)
        }
        XCTAssertFalse(exists(root.appending(path: "worktrees/" + TaskWorktreeNaming.slug(from: "가게 앱"))))
    }

    func testAWorktreeOfAnotherUsersRepositoryNamesTheWayIn() async throws {
        let repository = try repository()
        let service = TaskWorktreeService(
            layout: TaskWorktreeLayout(rootURL: root.appending(path: "worktrees", directoryHint: .isDirectory)),
            environment: Self.environment.merging(["GIT_TEST_ASSUME_DIFFERENT_OWNER": "1"]) { $1 })
        do {
            _ = try await service.create(from: repository, prompt: "Fix the login")
            XCTFail("Git doesn't open a repository of another user")
        } catch let GitDiffServiceError.anotherOwner(command) {
            XCTAssertTrue(command.hasPrefix("git config --global --add safe.directory "), command)
        }
        do {
            _ = try await service.create(from: root, prompt: "Fix the login")
            XCTFail("There is no repository here")
        } catch { XCTAssertEqual(error as? TaskWorktreeError, .notARepository) }
    }

    func testAWorktreeOfABareRepositoryIsRemovedWhereGitWantsItNamed() async throws {
        _ = try repository(named: "shop")
        let bare = root.appending(path: "shop.git", directoryHint: .isDirectory)
        try git(["clone", "-q", "--bare", "shop", "shop.git"], in: root)
        try git(["worktree", "add", "-q", "../main", "main"], in: bare)
        let explicit = ["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "safe.bareRepository", "GIT_CONFIG_VALUE_0": "explicit"]
        let service = TaskWorktreeService(
            layout: TaskWorktreeLayout(rootURL: root.appending(path: "worktrees", directoryHint: .isDirectory)),
            environment: Self.environment.merging(explicit) { $1 })
        let main = root.appending(path: "main", directoryHint: .isDirectory)
        let worktree = try await service.create(from: main, prompt: "Fix the login")
        XCTAssertTrue(exists(worktree.worktreeURL))
        let removed = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
        XCTAssertEqual(removed, .removed)
        XCTAssertFalse(exists(worktree.worktreeURL))
    }

    @MainActor
    func testATaskKeepsWhereItsWorktreeCameFromInEveryLayout() async throws {
        _ = try repository(named: "shop")
        try git(["clone", "-q", "--bare", "shop", "shop.git"], in: root)
        try git(["worktree", "add", "-q", "../main", "main"], in: root.appending(path: "shop.git"))
        try git(["clone", "-q", "--separate-git-dir=apart.git", "shop", "apart"], in: root)
        for name in ["main", "apart"] {
            let source = root.appending(path: name, directoryHint: .isDirectory)
            let worktree = try await service.create(from: source, prompt: "Fix the login")
            let store = SessionStore()
            let task = try await store.createSession(
                harness: .codex, workspaceURL: worktree.workspaceURL, runtimeExecutableURL: URL(filePath: "C:\\codex.exe"),
                title: "Task", workspaceOrigin: worktree.origin)
            let origin = try XCTUnwrap(task.originWorkspaceURL, name)
            XCTAssertTrue(Project.isSamePath(origin, worktree.sourceURL), name)
            XCTAssertEqual(task.branch, worktree.branch, name)
            let fork = try await store.createSession(
                harness: .codex, workspaceURL: worktree.workspaceURL, runtimeExecutableURL: URL(filePath: "C:\\codex.exe"),
                title: "Fork")
            XCTAssertEqual(fork.originWorkspacePath, task.originWorkspacePath, name)

            let removed = await service.cleanUp(workspaceURL: task.workspaceURL, recordedBranch: task.branch)
            XCTAssertEqual(removed, .removed, name)
            let restored = await service.restore(workspaceURL: task.workspaceURL, repositoryURL: origin, branch: task.branch)
            XCTAssertEqual(restored, .recreated, name)
        }
    }

    func testAnOlderTasksRepositoryIsFoundInItsProject() async throws {
        let shop = try repository(named: "shop")
        try git(["clone", "-q", "--bare", "shop", "shop.git"], in: root)
        try git(["worktree", "add", "-q", "../main", "main"], in: root.appending(path: "shop.git"))
        let main = root.appending(path: "main", directoryHint: .isDirectory)
        let worktree = try await service.create(from: main, prompt: "Fix the login")
        _ = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
        let found = await service.repository(ofWorktree: worktree.workspaceURL, branch: worktree.branch, among: [root, shop, main])
        XCTAssertTrue(Project.isSamePath(try XCTUnwrap(found), worktree.sourceURL))
        for (branch, folders) in [(worktree.branch, [root, shop]), ("yardlet/other", [main]), (nil, [main])] {
            let none = await service.repository(ofWorktree: worktree.workspaceURL, branch: branch, among: folders)
            XCTAssertNil(none)
        }
        let elsewhere = await service.repository(ofWorktree: main, branch: "main", among: [main])
        XCTAssertNil(elsewhere)
    }

    func testOneWorktreeWrittenInTwoCasesIsStillOneWorktree() throws {
        let layout = TaskWorktreeLayout(rootURL: root.appending(path: "worktrees", directoryHint: .isDirectory))
        let one = layout.worktreeURL(repositoryFolder: "repo", name: "fix")
        for other in [layout.worktreeURL(repositoryFolder: "Repo", name: "fix"),
                      layout.worktreeURL(repositoryFolder: "repo", name: "FIX").appending(path: "Sources"),
                      URL(filePath: one.nativePath.uppercased(), directoryHint: .isDirectory)] {
            XCTAssertTrue(layout.shareWorktree(one, other), other.nativePath)
        }
        XCTAssertFalse(layout.shareWorktree(one, layout.worktreeURL(repositoryFolder: "repo", name: "fix-2")))
        XCTAssertFalse(layout.shareWorktree(root, root))
    }

    func testAPathThatIsGoneComparesWithoutItsCase() throws {
        let gone = root.appending(path: "Gone/Worktree", directoryHint: .isDirectory)
        let other = URL(filePath: gone.nativePath.uppercased(), directoryHint: .isDirectory)
        XCTAssertEqual(TaskWorktreeService.comparablePath(gone), TaskWorktreeService.comparablePath(other))
        let drive = URL(filePath: "C:\\", directoryHint: .isDirectory).appending(path: "yardlet-\(Foundation.UUID().uuidString)")
        XCTAssertFalse(TaskWorktreeService.comparablePath(drive).contains("//"))
    }

    func testAWorktreeRegisteredInAnotherCaseComesBack() async throws {
        for ignoresCase in ["true", "false"] {
            let repository = try repository(named: "app-" + ignoresCase)
            let worktree = try await service.create(from: repository, prompt: "Fix the login")
            try FileManager.default.removeItem(at: worktree.worktreeURL)
            try git(["config", "core.ignorecase", ignoresCase], in: repository)
            let folder = worktree.worktreeURL.deletingLastPathComponent()
            let written = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent.uppercased())
                .appending(path: worktree.worktreeURL.lastPathComponent.uppercased(), directoryHint: .isDirectory)
            let recovery = await service.folderRecovery(workspaceURL: written, repositoryURL: repository,
                                                        branch: worktree.branch, worktreeName: nil)
            XCTAssertEqual(recovery, .worktree(worktree.branch), ignoresCase)
            let restored = await service.restore(workspaceURL: written, repositoryURL: repository, branch: worktree.branch)
            XCTAssertEqual(restored, .recreated, ignoresCase)
            XCTAssertTrue(exists(written.appending(path: "README.md")), ignoresCase)
        }
    }

    func testAFolderThatIsGoneIsNamed() async {
        let gone = root.appending(path: "gone", directoryHint: .isDirectory)
        do {
            _ = try await service.create(from: gone, prompt: "Fix the login")
            XCTFail("A folder that is gone has no worktree")
        } catch {
            XCTAssertEqual(error as? TaskWorktreeError, .gitFailed(UnreachableFolder(folder: gone).localizedDescription))
        }
    }

    func testUnsavedWorkKeepsTheWorktree() async throws {
        let repository = try repository()
        let worktree = try await service.create(from: repository, prompt: "Unsaved")
        try write("new\n", to: "메모.txt", in: worktree.worktreeURL)
        let kept = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
        XCTAssertEqual(kept, .keptUncommittedChanges)
        XCTAssertTrue(exists(worktree.worktreeURL.appending(path: "메모.txt")))
    }

    private func worktree(of name: String, attributes: String = "", settings: [[String]] = []) async throws -> TaskWorktree {
        let repository = try repository(named: name)
        for setting in [["core.autocrlf", "true"]] + settings { try git(["config"] + setting, in: repository) }
        try write(attributes, to: ".gitattributes", in: repository)
        for path in ["main.js", "other.js"] { try write("one\r\ntwo\r\n", to: path, in: repository) }
        try git(["add", "-A"], in: repository)
        try git(["commit", "-q", "-m", "Script"], in: repository)
        return try await service.create(from: repository, prompt: "Format")
    }

    func testAFileWithOtherLineEndsOnlyDoesNotKeepTheWorktree() async throws {
        for (name, attributes, text) in [("lf", "", "one\ntwo\n"), ("crlf", "* text=auto eol=lf\n", "one\r\ntwo\r\n")] {
            let worktree = try await worktree(of: name, attributes: attributes)
            try git(["config", "core.safecrlf", "true"], in: worktree.worktreeURL)
            try write(text, to: "main.js", in: worktree.worktreeURL)
            let count = try await GitDiffService().uncommittedFileCount(workspaceURL: worktree.worktreeURL)
            XCTAssertEqual(count, 0, name)
            let removed = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
            XCTAssertEqual(removed, .removed, name)
            XCTAssertFalse(exists(worktree.worktreeURL), name)
        }
    }

    func testAChangedWordBesideOtherLineEndsKeepsTheWorktree() async throws {
        let worktree = try await worktree(of: "word")
        try write("one\ntwo\n", to: "main.js", in: worktree.worktreeURL)
        try write("one\nthree\n", to: "other.js", in: worktree.worktreeURL)
        let count = try await GitDiffService().uncommittedFileCount(workspaceURL: worktree.worktreeURL)
        XCTAssertEqual(count, 1)
        let kept = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
        XCTAssertEqual(kept, .keptUncommittedChanges)
        XCTAssertEqual(try Data(contentsOf: worktree.worktreeURL.appending(path: "other.js")), Data("one\nthree\n".utf8))
    }

    func testWhatGitItselfLeavesOutOfADiffKeepsTheWorktree() async throws {
        let filtered = try await worktree(of: "filtered", attributes: "*.js filter=short\n",
                                          settings: [["filter.short.clean", "sed -e /note/d"]])
        try write("one\r\ntwo\r\nnote\r\n", to: "main.js", in: filtered.worktreeURL)
        let exact = try await worktree(of: "exact", attributes: "*.js -text\n")
        try write("one\ntwo\n", to: "main.js", in: exact.worktreeURL)
        for worktree in [filtered, exact] {
            let kept = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
            XCTAssertEqual(kept, .keptUncommittedChanges)
            XCTAssertTrue(exists(worktree.worktreeURL.appending(path: "main.js")))
        }
    }

    func testOnlyChangedPlainFilesCountAsLineEnds() {
        let blob = "422c2b7ab3b3c668038da977e4e93a5fc623169c", none = String(repeating: "0", count: 40)
        func rewrites(_ status: String, _ modes: String = ":100644 100644") -> LineEndRewrites? {
            LineEndRewrites(status: status, diff: "\(modes) \(blob) \(none) M\0w.js\0")
        }
        XCTAssertEqual(rewrites(" M w.js\0")?.blobs, [Array("w.js".utf8): blob])
        for status in ["", " M w.js", " M w.js\0?? new\0", "M  w.js\0", "MM w.js\0", " D w.js\0", " M other.js\0"] {
            XCTAssertNil(rewrites(status), status)
        }
        for modes in [":100644 100755", ":160000 160000", ":120000 120000"] { XCTAssertNil(rewrites(" M w.js\0", modes), modes) }
        for text in ["a\nb\n", "a\r\nb\r\n", "a\r\nb\n"] {
            XCTAssertEqual(LineEndRewrites.blob(ofLineFeedsIn: Data(text.utf8), like: blob), blob, text)
        }
        XCTAssertNotEqual(LineEndRewrites.blob(ofLineFeedsIn: Data("a\rb\r".utf8), like: blob), blob)
        XCTAssertEqual(LineEndRewrites.entries(in: "R  new\0 M old\0 M w.js\0?? x\0"), ["R  new", " M w.js", "?? x"])
    }

    func testAProgramStillInTheFolderDoesNotKeepTheTaskFromComingBack() async throws {
        let repository = try repository()
        let worktree = try await service.create(from: repository, prompt: "Held")
        let holder = Process()
        holder.executableURL = URL(filePath: "C:\\Windows\\System32\\PING.EXE")
        holder.arguments = ["-n", "60", "127.0.0.1"]
        holder.currentDirectoryURL = worktree.worktreeURL
        holder.standardOutput = FileHandle.nullDevice
        try holder.run()
        defer { holder.terminate() }

        let removed = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
        XCTAssertEqual(removed, .removed)
        XCTAssertFalse(exists(worktree.worktreeURL.appending(path: "README.md")))
        let restored = await service.restore(workspaceURL: worktree.workspaceURL, repositoryURL: repository,
                                             branch: worktree.branch)
        XCTAssertEqual(restored, .recreated)
        XCTAssertTrue(exists(worktree.worktreeURL.appending(path: "README.md")))
    }

    private func worktreeWithIgnoredFile(in repository: URL) async throws -> TaskWorktree {
        try write("modules/\n", to: ".gitignore", in: repository)
        try git(["add", ".gitignore"], in: repository)
        try git(["commit", "-q", "-m", "Ignore"], in: repository)
        let worktree = try await service.create(from: repository, prompt: "Busy")
        try FileManager.default.createDirectory(at: worktree.worktreeURL.appending(path: "modules/도구"),
                                                withIntermediateDirectories: true)
        try write("kept\n", to: "modules/도구/held.txt", in: worktree.worktreeURL)
        return worktree
    }

    func testAFileInUseKeepsTheWholeWorktree() async throws {
        let repository = try repository()
        let worktree = try await worktreeWithIgnoredFile(in: repository)
        let held = worktree.worktreeURL.appending(path: "modules/도구/held.txt")
        let opened = held.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        let handle = try XCTUnwrap(opened)
        XCTAssertNotEqual(handle, INVALID_HANDLE_VALUE)
        let kept = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
        CloseHandle(handle)

        XCTAssertEqual(kept, .failed(L10n.format("“%@” can't be deleted. A program may still be using it.",
                                                 "modules\\도구\\held.txt")))
        for path in ["README.md", "앱/main.txt", ".git", "modules/도구/held.txt"] {
            XCTAssertTrue(exists(worktree.worktreeURL.appending(path: path)), path)
        }
        let untouched = await service.restore(workspaceURL: worktree.workspaceURL, repositoryURL: repository,
                                              branch: worktree.branch)
        XCTAssertEqual(untouched, .notNeeded)
        let removed = await service.cleanUp(workspaceURL: worktree.workspaceURL, recordedBranch: worktree.branch)
        XCTAssertEqual(removed, .removed)
        XCTAssertFalse(exists(worktree.worktreeURL))
    }

    func testAHalfRemovedWorktreeComesBackBesideWhatWasLeft() async throws {
        let repository = try repository()
        let worktree = try await worktreeWithIgnoredFile(in: repository)
        for path in ["README.md", ".git"] {
            try FileManager.default.removeItem(at: worktree.worktreeURL.appending(path: path))
        }
        try git(["worktree", "prune"], in: repository)

        let restored = await service.restore(workspaceURL: worktree.workspaceURL, repositoryURL: repository,
                                             branch: worktree.branch)
        let leftovers = worktree.worktreeURL.deletingLastPathComponent().appending(path: "busy-leftover")
        XCTAssertEqual(restored, .recreatedBeside(leftovers: leftovers.nativePath))
        XCTAssertTrue(exists(worktree.worktreeURL.appending(path: "README.md")))
        XCTAssertFalse(exists(worktree.worktreeURL.appending(path: "modules")))
        XCTAssertTrue(exists(leftovers.appending(path: "modules/도구/held.txt")))
        let again = await service.restore(workspaceURL: worktree.workspaceURL, repositoryURL: repository,
                                          branch: worktree.branch)
        XCTAssertEqual(again, .notNeeded)
    }

    func testLeftoversGoBackWhenTheWorktreeCannotBeMade() async throws {
        let repository = try repository()
        let worktree = try await worktreeWithIgnoredFile(in: repository)
        try FileManager.default.removeItem(at: worktree.worktreeURL.appending(path: ".git"))
        try git(["worktree", "prune"], in: repository)
        try git(["switch", "-q", worktree.branch], in: repository)

        let restored = await service.restore(workspaceURL: worktree.workspaceURL, repositoryURL: repository,
                                             branch: worktree.branch)
        guard case .failed = restored else { return XCTFail("\(restored)") }
        XCTAssertTrue(exists(worktree.worktreeURL.appending(path: "modules/도구/held.txt")))
        XCTAssertFalse(exists(worktree.worktreeURL.deletingLastPathComponent().appending(path: "busy-leftover")))
    }
}
