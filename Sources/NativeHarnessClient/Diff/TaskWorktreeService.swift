import Foundation

actor TaskWorktreeService {
    nonisolated let layout: TaskWorktreeLayout
    private let executableURL: URL
    private let timeout: Duration
    private let checkoutTimeout: Duration
    private let environment: [String: String]
    private let outputLimit = 1024 * 1024

    init(
        layout: TaskWorktreeLayout = .live(),
        executableURL: URL = GitExecutableLocator.preferredURL(),
        timeout: Duration = .seconds(30),
        checkoutTimeout: Duration = .seconds(300),
        environment: [String: String] = [:]
    ) {
        self.layout = layout
        self.executableURL = executableURL
        self.timeout = timeout
        self.checkoutTimeout = checkoutTimeout
        self.environment = environment
    }

    func create(from folder: URL, prompt: String) async throws -> TaskWorktree {
        do {
            return try await makeWorktree(from: folder, prompt: prompt)
        } catch TaskWorktreeError.timedOut {
            throw TaskWorktreeError.gitFailed(TaskWorktreeError.timedOut.localizedDescription)
        }
    }

    private func makeWorktree(from folder: URL, prompt: String) async throws -> TaskWorktree {
        let location = try await run(["rev-parse", "--show-prefix", "--path-format=absolute",
                                      "--show-toplevel", "--git-common-dir"], in: folder)
        guard location.status == 0 else { throw TaskWorktreeError.notARepository }
        let lines = location.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 3, !lines[1].isEmpty, !lines[2].isEmpty else { throw TaskWorktreeError.notARepository }
        let prefix = lines[0]
        let toplevel = URL(filePath: lines[1], directoryHint: .isDirectory)
        let commonDirectory = URL(filePath: lines[2], directoryHint: .isDirectory)

        let head = try await run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: toplevel)
        let baseCommit = firstLine(head.text)
        guard head.status == 0, !baseCommit.isEmpty else { throw TaskWorktreeError.noCommits }

        let repository = commonDirectory.lastPathComponent == ".git"
            ? commonDirectory.deletingLastPathComponent()
            : toplevel
        let repositoryFolder = TaskWorktreeNaming.slug(from: repository.lastPathComponent, fallback: "repository")
        let branches = try await run(["for-each-ref", "--format=%(refname)", "refs/heads/"], in: toplevel)
        try check(branches)
        let existingBranches = Set(branches.text.split(separator: "\n").map(String.init))
        let registered = try await registeredWorktreePaths(in: toplevel)
        let slug = TaskWorktreeNaming.slug(from: prompt)
        guard let name = TaskWorktreeNaming.candidates(for: slug).first(where: { name in
            let url = layout.worktreeURL(repositoryFolder: repositoryFolder, name: name)
            return !existingBranches.contains("refs/heads/" + TaskWorktreeLayout.branchPrefix + name)
                && !FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
                && !registered.contains(Self.comparablePath(url))
        }) else {
            throw TaskWorktreeError.gitFailed(L10n.string("Every worktree name for this task is already taken."))
        }
        let worktreeURL = layout.worktreeURL(repositoryFolder: repositoryFolder, name: name)
        let branch = TaskWorktreeLayout.branchPrefix + name
        do {
            try prepareFolder(for: worktreeURL)
        } catch {
            throw TaskWorktreeError.gitFailed(error.localizedDescription)
        }

        do {
            let added = try await run(
                Self.withoutLargeFileFilter + ["worktree", "add", "-b", branch, Self.argument(worktreeURL), baseCommit],
                in: toplevel, timeout: checkoutTimeout
            )
            try check(added)
        } catch {
            await discardCreated(worktreeURL: worktreeURL, branch: branch, baseCommit: baseCommit, in: toplevel)
            throw error
        }

        let workspaceURL = prefix.isEmpty
            ? worktreeURL
            : worktreeURL.appending(path: prefix, directoryHint: .isDirectory)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspaceURL.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue else {
            await discardCreated(worktreeURL: worktreeURL, branch: branch, baseCommit: baseCommit, in: toplevel)
            throw TaskWorktreeError.missingFolder(folder.lastPathComponent)
        }
        return TaskWorktree(
            workspaceURL: URL(filePath: ProjectSidebarPresentation.normalizedPath(for: workspaceURL)),
            worktreeURL: URL(filePath: ProjectSidebarPresentation.normalizedPath(for: worktreeURL)),
            sourceURL: toplevel,
            branch: branch,
            baseCommit: baseCommit,
            largeFilesLeftAsPointers: await fillLargeFiles(in: worktreeURL)
        )
    }

    private static let withoutLargeFileFilter = ["-c", "filter.lfs.clean=", "-c", "filter.lfs.smudge=",
                                                 "-c", "filter.lfs.process=", "-c", "filter.lfs.required=false"]

    private func fillLargeFiles(in worktreeURL: URL) async -> Int {
        guard let listed = try? await run(["ls-files", "-z", ":(attr:filter=lfs)"], in: worktreeURL),
              listed.status == 0 else { return 0 }
        let count = listed.text.split(separator: "\0").count
        guard count > 0 else { return 0 }
        guard let filled = try? await run(["lfs", "checkout"], in: worktreeURL, timeout: checkoutTimeout),
              filled.status == 0,
              let local = try? await run(["lfs", "ls-files"], in: worktreeURL), local.status == 0 else { return count }
        return local.text.split(separator: "\n").filter { $0.split(separator: " ").dropFirst().first == "-" }.count
    }

    func discard(_ worktree: TaskWorktree) async {
        let removed = try? await run(["worktree", "remove", Self.argument(worktree.worktreeURL)],
                                     in: worktree.sourceURL, timeout: checkoutTimeout)
        guard removed?.status == 0 else { return }
        _ = try? await run(["update-ref", "-d", "refs/heads/" + worktree.branch, worktree.baseCommit],
                           in: worktree.sourceURL)
        removeEmptyRepositoryFolder(of: worktree.worktreeURL)
    }

    private func discardCreated(worktreeURL: URL, branch: String, baseCommit: String, in repository: URL) async {
        let path = Self.argument(worktreeURL)
        _ = try? await run(["worktree", "remove", "--force", path], in: repository)
        var gitIsDirectory: ObjCBool = false
        let hasWorktreeGitFile = FileManager.default.fileExists(atPath: path + "/.git", isDirectory: &gitIsDirectory)
            && !gitIsDirectory.boolValue
        let isEmptyFolder = (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty == true
        if hasWorktreeGitFile || isEmptyFolder { try? FileManager.default.removeItem(at: worktreeURL) }
        _ = try? await run(["update-ref", "-d", "refs/heads/" + branch, baseCommit], in: repository)
        removeEmptyRepositoryFolder(of: worktreeURL)
    }

    func cleanUp(workspaceURL: URL, recordedBranch: String?) async -> TaskWorktreeCleanup {
        guard let worktreeURL = layout.worktreeURL(containing: workspaceURL) else { return .untouched }
        let path = Self.argument(worktreeURL)
        guard FileManager.default.fileExists(atPath: path) else { return .untouched }
        do {
            guard try await isLinkedWorktree(worktreeURL) else { return .untouched }
            let status = try await run(["status", "--porcelain=v1", "-z",
                                        "--untracked-files=normal", "--ignore-submodules=none"], in: worktreeURL)
            try check(status)
            guard status.text.isEmpty else { return .keptUncommittedChanges }

            let headBranch = try await self.headBranch(of: worktreeURL)
            var ownBranches: [String] = []
            for candidate in [headBranch, recordedBranch].compactMap({ $0 })
            where candidate.hasPrefix(TaskWorktreeLayout.branchPrefix) && !ownBranches.contains(candidate) {
                if try await branchExists(candidate, in: worktreeURL) { ownBranches.append(candidate) }
            }
            let head = try await run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: worktreeURL)
            let tips = (head.status == 0 ? [(firstLine(head.text), headBranch)] : [])
                + ownBranches.map { ("refs/heads/" + $0, Optional($0)) }
            for (tip, branch) in tips {
                let unique = try await run(
                    ["rev-list", "--count", tip, "--not"] + ownBranches.map { "--exclude=" + $0 } + ["--branches"],
                    in: worktreeURL
                )
                try check(unique)
                guard firstLine(unique.text) == "0" else { return .keptUnmergedCommits(branch: branch) }
            }

            let removed = try await run(["worktree", "remove", path], in: worktreeURL, timeout: checkoutTimeout)
            guard removed.status == 0 else { return .failed(message(of: removed)) }
            removeEmptyRepositoryFolder(of: worktreeURL)
            return .removed
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func restore(workspaceURL: URL, repositoryURL: URL?, branch: String?,
                 worktreeName: String? = nil) async -> TaskWorktreeRestoration {
        guard let worktreeURL = worktreeURL(containing: workspaceURL, named: worktreeName) else { return .notNeeded }
        let path = Self.argument(worktreeURL)
        guard !FileManager.default.fileExists(atPath: path) else { return .notNeeded }
        guard let repositoryURL,
              FileManager.default.fileExists(atPath: repositoryURL.path(percentEncoded: false)) else {
            return .repositoryMissing(repositoryURL?.path(percentEncoded: false) ?? "")
        }
        do {
            guard let branch, try await branchExists(branch, in: repositoryURL) else { return .branchMissing(branch) }
            try prepareFolder(for: worktreeURL)
            let add = Self.withoutLargeFileFilter + ["worktree", "add", path, branch]
            var added = try await run(add, in: repositoryURL, timeout: checkoutTimeout)
            if added.status != 0,
               try await registeredWorktreePaths(in: repositoryURL).contains(Self.comparablePath(worktreeURL)) {
                _ = try await run(["worktree", "remove", path], in: repositoryURL)
                added = try await run(add, in: repositoryURL, timeout: checkoutTimeout)
            }
            guard added.status == 0 else {
                removeEmptyRepositoryFolder(of: worktreeURL)
                return .failed(message(of: added))
            }
            _ = await fillLargeFiles(in: worktreeURL)
            return .recreated
        } catch {
            removeEmptyRepositoryFolder(of: worktreeURL)
            return .failed(error.localizedDescription)
        }
    }

    func folderRecovery(workspaceURL: URL, repositoryURL: URL?, branch: String?,
                        worktreeName: String?) async -> TaskFolderRecovery {
        guard let worktree = worktreeURL(containing: workspaceURL, named: worktreeName) else {
            return repositoryURL == nil ? .emptyFolder : .unavailable
        }
        if FileManager.default.fileExists(atPath: Self.argument(worktree)) {
            return Project.isSamePath(workspaceURL, worktree) ? .unavailable : .emptyFolder
        }
        guard let repositoryURL, FileManager.default.fileExists(atPath: repositoryURL.nativePath) else { return .unavailable }
        do {
            let list = try await run(["worktree", "list", "--porcelain"], in: repositoryURL)
            try check(list)
            let own = Self.comparablePath(worktree)
            let repository = Self.comparablePath(repositoryURL)
            var current: String?
            var foundRepository = false
            for line in list.text.split(separator: "\n") {
                if line.hasPrefix("worktree ") {
                    current = Self.comparablePath(URL(filePath: String(line.dropFirst("worktree ".count))))
                    if current == repository { foundRepository = true }
                } else if let branch, line == "branch refs/heads/" + branch, current != own {
                    return .unavailable
                }
            }
            guard foundRepository else { return .unavailable }
            guard let branch, try await branchExists(branch, in: repositoryURL) else { return .emptyFolder }
            return .worktree(branch)
        } catch {
            return .unavailable
        }
    }

    nonisolated func worktreeURL(containing workspaceURL: URL, named name: String?) -> URL? {
        if let worktreeURL = layout.worktreeURL(containing: workspaceURL) { return worktreeURL }
        guard let name, !name.isEmpty else { return nil }
        var folder = URL(filePath: ProjectSidebarPresentation.normalizedPath(for: workspaceURL), directoryHint: .isDirectory)
        while folder.path(percentEncoded: false) != "/" {
            if folder.lastPathComponent == name { return folder }
            folder = folder.deletingLastPathComponent()
        }
        return nil
    }

    private func isLinkedWorktree(_ worktreeURL: URL) async throws -> Bool {
        let result = try await run(["rev-parse", "--path-format=absolute", "--show-toplevel",
                                    "--git-common-dir", "--git-dir"], in: worktreeURL)
        guard result.status == 0 else { return false }
        let lines = result.text.split(separator: "\n").map(String.init)
        return lines.count >= 3
            && Self.comparablePath(URL(filePath: lines[0])) == Self.comparablePath(worktreeURL)
            && Self.comparablePath(URL(filePath: lines[1])) != Self.comparablePath(URL(filePath: lines[2]))
    }

    private func headBranch(of worktreeURL: URL) async throws -> String? {
        let result = try await run(["symbolic-ref", "--quiet", "HEAD"], in: worktreeURL)
        let reference = firstLine(result.text)
        guard result.status == 0, reference.hasPrefix("refs/heads/") else { return nil }
        return String(reference.dropFirst("refs/heads/".count))
    }

    private func branchExists(_ branch: String, in directory: URL) async throws -> Bool {
        let result = try await run(["show-ref", "--verify", "--quiet", "refs/heads/" + branch], in: directory)
        if result.status == 1 { return false }
        try check(result)
        return true
    }

    private func registeredWorktreePaths(in directory: URL) async throws -> Set<String> {
        let result = try await run(["worktree", "list", "--porcelain"], in: directory)
        try check(result)
        return Set(result.text.split(separator: "\n").compactMap { line in
            line.hasPrefix("worktree ")
                ? Self.comparablePath(URL(filePath: String(line.dropFirst("worktree ".count))))
                : nil
        })
    }

    private func prepareFolder(for worktreeURL: URL) throws {
        try FileManager.default.createDirectory(at: worktreeURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        guard layout.worktreeURL(containing: worktreeURL) != nil else { return }
        let marker = layout.rootURL.appending(path: ".metadata_never_index")
        if !FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) {
            FileManager.default.createFile(atPath: marker.path(percentEncoded: false), contents: nil)
        }
    }

    private func removeEmptyRepositoryFolder(of worktreeURL: URL) {
        let folder = worktreeURL.deletingLastPathComponent()
        guard Self.comparablePath(folder.deletingLastPathComponent()) == Self.comparablePath(layout.rootURL),
              let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)),
              contents.allSatisfy({ $0 == ".DS_Store" }) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    private static func argument(_ url: URL) -> String {
        ProjectSidebarPresentation.normalizedPath(for: url)
    }

    static func comparablePath(_ url: URL) -> String {
        var existing = URL(filePath: ProjectSidebarPresentation.normalizedPath(for: url))
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path(percentEncoded: false)),
              existing.path(percentEncoded: false) != "/" {
            missing.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var resolved = existing.path(percentEncoded: false)
        if let real = CanonicalPath.resolve(resolved) { resolved = real }
        return ([resolved == "/" ? "" : resolved] + missing).joined(separator: "/")
    }

    private struct Output {
        let text: String
        let errorText: String
        let status: Int32
    }

    private func check(_ output: Output) throws {
        guard output.status == 0 else { throw TaskWorktreeError.gitFailed(message(of: output)) }
    }

    private func message(of output: Output) -> String {
        let lines = output.errorText
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let failures = lines.compactMap { line -> String? in
            for prefix in ["fatal:", "error:"] where line.hasPrefix(prefix) {
                return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }
        let message = (failures.isEmpty ? lines : failures).joined(separator: " ")
        return message.isEmpty ? L10n.format("Git exited with status %d.", output.status) : message
    }

    private func firstLine(_ text: String) -> String {
        String(text.prefix { !$0.isNewline })
    }

    private func run(_ arguments: [String], in directory: URL, timeout: Duration? = nil) async throws -> Output {
        let deadline = ContinuousClock.now + (timeout ?? self.timeout)
        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: "nhc-worktree-\(UUID().uuidString).out")
        let errorURL = outputURL.deletingPathExtension().appendingPathExtension("err")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errorURL)
        }
        let outputHandle = try FileHandle(forWritingTo: outputURL)
        defer { try? outputHandle.close() }
        let errorHandle = try FileHandle(forWritingTo: errorURL)
        defer { try? errorHandle.close() }

        let process = Process()
        process.executableURL = executableURL
        process.currentDirectoryURL = directory
        process.arguments = ["-c", "core.hooksPath=/dev/null"] + arguments
        process.environment = GitExecutableLocator.environment(
            for: executableURL,
            overrides: ["GIT_PAGER": "cat", "PAGER": "cat", "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"]
        ).merging(environment) { _, new in new }
        process.standardInput = FileHandle.childNullDevice()
        process.standardOutput = outputHandle
        process.standardError = errorHandle
        do {
            try NativeProcessTree.run(process)
        } catch {
            throw TaskWorktreeError.gitFailed(error.localizedDescription)
        }
        do {
            while process.isRunning {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    NativeProcessTree.terminate(process: process)
                    throw TaskWorktreeError.timedOut
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        } catch {
            if process.isRunning { NativeProcessTree.terminate(process: process) }
            throw error
        }
        let outputReader = try FileHandle(forReadingFrom: outputURL)
        defer { try? outputReader.close() }
        let errorReader = try FileHandle(forReadingFrom: errorURL)
        defer { try? errorReader.close() }
        return Output(
            text: String(decoding: try outputReader.read(upToCount: outputLimit) ?? Data(), as: UTF8.self),
            errorText: String(decoding: try errorReader.read(upToCount: 64 * 1024) ?? Data(), as: UTF8.self),
            status: process.terminationStatus
        )
    }
}
