import Foundation

actor TaskWorktreeService {
    nonisolated let layout: TaskWorktreeLayout
    private var executableURL: URL
    private let timeout: Duration
    private let checkoutTimeout: Duration
    private let environment: [String: String]
    private let outputLimit = 1024 * 1024
    private var namesBeingMade: Set<String> = []
    private static let triesBesideAnotherCopy = 3
    private static let folderTriesBesideAnotherCopy = 10
    private static let triesBesideAHalfMadeWorktree = 20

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

    static func refusal(_ words: String) -> any Error {
        let refusal = GitDiffService.refusal(words)
        return refusal == .notARepository ? TaskWorktreeError.notARepository : refusal
    }

    private struct Place {
        let prefix: String
        let toplevel: URL
        let commonDirectory: URL
        let repositoryFolder: String
    }

    private static let absolutePaths = "--path-format=absolute"

    static func lines(ofPaths text: String) throws -> [String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !lines.contains(absolutePaths) else { throw TaskWorktreeError.gitIsTooOld }
        return lines
    }

    private func place(of folder: URL) async throws -> Place {
        let location = try await run(["rev-parse", "--show-prefix", Self.absolutePaths,
                                      "--show-toplevel", "--git-common-dir"], in: folder)
        guard location.status == 0 else { throw Self.refusal(location.errorText) }
        let lines = try Self.lines(ofPaths: location.text)
        guard lines.count >= 3, !lines[1].isEmpty, !lines[2].isEmpty else { throw TaskWorktreeError.notARepository }
        let toplevel = URL(filePath: lines[1], directoryHint: .isDirectory)
        let commonDirectory = URL(filePath: lines[2], directoryHint: .isDirectory)
        let repository = commonDirectory.lastPathComponent == ".git"
            ? commonDirectory.deletingLastPathComponent()
            : toplevel
        return Place(prefix: lines[0], toplevel: toplevel, commonDirectory: commonDirectory,
                     repositoryFolder: TaskWorktreeNaming.slug(from: repository.lastPathComponent, fallback: "repository"))
    }

    func repository(ofWorktree workspaceURL: URL, branch: String?, among folders: [URL]) async -> URL? {
        guard let branch, let folder = layout.worktreeURL(containing: workspaceURL)?.deletingLastPathComponent() else {
            return nil
        }
        var found: [String: URL] = [:]
        for candidate in folders {
            guard let place = try? await place(of: candidate),
                  Project.isSamePath(layout.rootURL.appending(path: place.repositoryFolder), folder),
                  (try? await branchExists(branch, in: place.toplevel)) == true else { continue }
            let repository = Self.comparablePath(place.commonDirectory)
            if found[repository] == nil { found[repository] = place.toplevel }
        }
        return found.count == 1 ? found.values.first : nil
    }

    private func makeWorktree(from folder: URL, prompt: String) async throws -> TaskWorktree {
        let place = try await place(of: folder)
        let toplevel = place.toplevel
        let head = try await run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: toplevel)
        let baseCommit = firstLine(head.text)
        guard head.status == 0, !baseCommit.isEmpty else { throw TaskWorktreeError.noCommits }

        let branches = try await run(["for-each-ref", "--format=%(refname)", "refs/heads/"], in: toplevel)
        try check(branches)
        let existingBranches = Set(branches.text.split(separator: "\n").map(String.init))
        let registered = try await registeredWorktreePaths(in: toplevel)
        let slug = TaskWorktreeNaming.slug(from: prompt)
        for name in TaskWorktreeNaming.candidates(for: slug) {
            let worktreeURL = layout.worktreeURL(repositoryFolder: place.repositoryFolder, name: name)
            let branch = TaskWorktreeLayout.branchPrefix + name
            let key = Self.comparablePath(worktreeURL)
            guard !existingBranches.contains("refs/heads/" + branch), registered[key] == nil,
                  !namesBeingMade.contains(key), try makeOwnFolder(worktreeURL) else { continue }
            namesBeingMade.insert(key)
            defer { namesBeingMade.remove(key) }
            do {
                guard try await makeOwnBranch(branch, at: baseCommit, in: place.toplevel) else {
                    removeOwnEmptyFolder(worktreeURL)
                    continue
                }
            } catch {
                removeOwnEmptyFolder(worktreeURL)
                throw error
            }
            do {
                return try await checkOut(branch, baseCommit: baseCommit, into: worktreeURL, of: place, folder: folder)
            } catch {
                await Task {
                    await discardCreated(worktreeURL: worktreeURL, branch: branch, baseCommit: baseCommit, in: place.toplevel)
                }.value
                throw error
            }
        }
        throw TaskWorktreeError.gitFailed(L10n.string("Every worktree name for this task is already taken."))
    }

    private func makeOwnFolder(_ worktreeURL: URL) throws -> Bool {
        var tries = Self.folderTriesBesideAnotherCopy
        while true {
            guard !FileManager.default.fileExists(atPath: worktreeURL.path(percentEncoded: false)) else { return false }
            do {
                try prepareFolder(for: worktreeURL)
                try FileManager.default.createDirectory(at: worktreeURL, withIntermediateDirectories: false)
                return true
            } catch {
                if FileManager.default.fileExists(atPath: worktreeURL.path(percentEncoded: false)) { return false }
                tries -= 1
                guard tries > 0 else { throw TaskWorktreeError.gitFailed(error.localizedDescription) }
                Thread.sleep(forTimeInterval: 0.03)
            }
        }
    }

    private func makeOwnBranch(_ branch: String, at baseCommit: String, in repository: URL) async throws -> Bool {
        var tries = Self.triesBesideAnotherCopy
        while true {
            let made = try await Task {
                try await run(["update-ref", "-m", "branch: Created from " + baseCommit, "refs/heads/" + branch, baseCommit,
                               String(repeating: "0", count: baseCommit.count)], in: repository)
            }.value
            if made.status == 0 { return true }
            if try await branchExists(branch, in: repository) { return false }
            tries -= 1
            if tries == 0 { try check(made) }
        }
    }

    private func removeOwnEmptyFolder(_ worktreeURL: URL) {
        _ = FileLinks.removeEmptyFolder(at: Self.argument(worktreeURL))
        removeEmptyRepositoryFolder(of: worktreeURL)
    }

    private func checkOut(_ branch: String, baseCommit: String, into worktreeURL: URL, of place: Place,
                          folder: URL) async throws -> TaskWorktree {
        var tries = Self.triesBesideAnotherCopy
        while true {
            let added = try await run(Self.withoutLargeFileFilter + ["worktree", "add", Self.argument(worktreeURL), branch],
                                      in: place.toplevel, timeout: checkoutTimeout)
            tries -= 1
            if added.status == 0 { break }
            guard tries > 0, added.errorText.contains("fatal: could not create "), Self.isEmptyOrMissing(worktreeURL) else {
                try check(added)
                break
            }
        }
        let workspaceURL = place.prefix.isEmpty
            ? worktreeURL
            : worktreeURL.appending(path: place.prefix, directoryHint: .isDirectory)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspaceURL.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue else { throw TaskWorktreeError.missingFolder(folder.lastPathComponent) }
        return TaskWorktree(
            workspaceURL: URL(filePath: ProjectSidebarPresentation.normalizedPath(for: workspaceURL)),
            worktreeURL: URL(filePath: ProjectSidebarPresentation.normalizedPath(for: worktreeURL)),
            sourceURL: place.toplevel,
            branch: branch,
            baseCommit: baseCommit,
            largeFilesLeftAsPointers: await fillLargeFiles(in: worktreeURL)
        )
    }

    private static func isEmptyOrMissing(_ folder: URL) -> Bool {
        let path = folder.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return true }
        return (try? FileManager.default.contentsOfDirectory(atPath: path).isEmpty) ?? false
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
        if await isCheckedOut(branch, at: worktreeURL, in: repository) {
            _ = try? await run(["worktree", "remove", "--force", "--force", Self.argument(worktreeURL)],
                               in: repository, timeout: checkoutTimeout)
            try? FileManager.default.removeItem(at: worktreeURL)
        } else {
            _ = FileLinks.removeEmptyFolder(at: Self.argument(worktreeURL))
        }
        _ = try? await run(["update-ref", "-d", "refs/heads/" + branch, baseCommit], in: repository)
        removeEmptyRepositoryFolder(of: worktreeURL)
    }

    private func isCheckedOut(_ branch: String, at worktreeURL: URL, in repository: URL) async -> Bool {
        guard let list = try? await run(["worktree", "list", "--porcelain"], in: repository), list.status == 0 else {
            return false
        }
        let own = Self.comparablePath(worktreeURL)
        var current: String?
        for line in list.text.split(separator: "\n") {
            if line.hasPrefix("worktree ") {
                current = Self.comparablePath(URL(filePath: String(line.dropFirst("worktree ".count))))
            } else if line == "branch refs/heads/" + branch {
                return current == own
            }
        }
        return false
    }

    func cleanUp(workspaceURL: URL, recordedBranch: String?) async -> TaskWorktreeCleanup {
        guard let worktreeURL = layout.worktreeURL(containing: workspaceURL) else { return .untouched }
        let path = Self.argument(worktreeURL)
        guard FileManager.default.fileExists(atPath: path) else { return .untouched }
        do {
            guard let commonDirectory = try await commonDirectory(ofLinked: worktreeURL) else { return .untouched }
            let status = try await run(Self.everyChange, in: worktreeURL)
            try check(status)
            if !status.text.isEmpty {
                guard await settlesLineEnds(of: status, in: worktreeURL) else { return .keptUncommittedChanges }
            }
            guard try await !filledSubmodules(in: worktreeURL).hasChanges else { return .keptUncommittedChanges }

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

            if let kept = await Self.undeletable(in: worktreeURL) {
                return .failed(L10n.format("“%@” can't be deleted. A program may still be using it.", kept))
            }
            let remove = ["--git-dir=" + Self.argument(commonDirectory), "-c", "core.longpaths=true", "worktree", "remove"]
            var removed = try await run(remove + [path], in: commonDirectory, timeout: checkoutTimeout)
            if removed.status != 0, !Self.isEmptyFolder(path) {
                let filled = try await filledSubmodules(in: worktreeURL)
                guard !filled.hasChanges else { return .keptUncommittedChanges }
                let submodules = try await storedSubmodules(of: worktreeURL) + filled.repositories
                for submodule in submodules {
                    if try await holdsOwnWork(submodule) { return .keptSubmoduleCommits(submodule.name) }
                }
                if !submodules.isEmpty {
                    let left = try await run(Self.everyChange, in: worktreeURL)
                    try check(left)
                    guard left.text.isEmpty else { return .keptUncommittedChanges }
                    removed = try await run(remove + ["--force", path], in: commonDirectory, timeout: checkoutTimeout)
                }
            }
            guard removed.status == 0 || Self.isEmptyFolder(path) else { return .failed(message(of: removed)) }
            if removed.status != 0 { try? FileManager.default.removeItem(at: worktreeURL) }
            #if os(Windows)
            UndeletableFiles.removeLinks(leftIn: worktreeURL)
            #endif
            removeEmptyRepositoryFolder(of: worktreeURL)
            return .removed
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private struct FilledSubmodules {
        var repositories: [SubmoduleRepository] = []
        var hasChanges = false
    }

    private func storedSubmodules(of worktreeURL: URL) async throws -> [SubmoduleRepository] {
        try SubmoduleRepository.stored(in: await storeOfSubmodules(of: worktreeURL))
    }

    private func storeOfSubmodules(of worktreeURL: URL) async throws -> URL {
        let own = try await run(["rev-parse", "--absolute-git-dir"], in: worktreeURL)
        try check(own)
        return URL(filePath: firstLine(own.text), directoryHint: .isDirectory)
            .appending(path: "modules", directoryHint: .isDirectory)
    }

    private func filledSubmodules(in folder: URL, named prefix: String = "") async throws -> FilledSubmodules {
        let limit = 256 * 1024 * 1024
        let listed = try await run(["ls-files", "--stage", "-z"], in: folder, limit: limit)
        try check(listed)
        guard listed.text.utf8.count < limit else { throw TaskWorktreeError.timedOut }
        var found = FilledSubmodules()
        for entry in listed.text.utf8.split(separator: 0) where entry.starts(with: "160000 ".utf8) {
            let path = String(decoding: entry.drop { $0 != UInt8(ascii: "\t") }.dropFirst(), as: UTF8.self)
            guard !path.isEmpty else { continue }
            let place = folder.appending(path: path, directoryHint: .isDirectory)
            let repository = place.appending(path: ".git")
            guard FileManager.default.fileExists(atPath: repository.nativePath) else {
                if SubmoduleRepository.holdsFiles(place) { found.hasChanges = true }
                continue
            }
            let status = try await run(Self.everyChange, in: place)
            try check(status)
            if !status.text.isEmpty { found.hasChanges = true }
            if SubmoduleRepository.isFolder(repository) {
                found.repositories += try SubmoduleRepository.whole(named: prefix + path, in: repository)
            }
            let inside = try await filledSubmodules(in: place, named: prefix + path + "/")
            found.repositories += inside.repositories
            if inside.hasChanges { found.hasChanges = true }
        }
        return found
    }

    private static let mostCommitsAsked = 400
    private static let triesToPutBack = 5

    private func holdsOwnWork(_ submodule: SubmoduleRepository) async throws -> Bool {
        let path = Self.argument(submodule.folder)
        guard try SubmoduleRepository.stored(in: submodule.folder.appending(path: "worktrees")).isEmpty else { return true }
        func ask(_ arguments: [String]) async throws -> Output {
            try await run(["--git-dir=" + path, "--work-tree=" + path] + arguments, in: submodule.folder)
        }
        let kept = try await ask(["for-each-ref", "--count=1", "--format=%(refname)", "refs/stash", "refs/notes"])
        guard kept.status == 0, kept.text.isEmpty else { return true }
        let steps = try await ask(["-c", "log.showSignature=false", "log", "--walk-reflogs", "--format=%H %gs", "HEAD"])
        guard steps.status == 0, steps.text.utf8.count < outputLimit else { return true }
        let isShallow = FileManager.default.fileExists(atPath: submodule.folder.appending(path: "shallow").nativePath)
        guard let made = SubmoduleRepository.commitsMade(headSteps: steps.text, isShallow: isShallow),
              made.count <= Self.mostCommitsAsked else { return true }
        let apart = try await ask(["rev-list", "--max-count=1"] + made + ["--branches", "--not", "--remotes"])
        return apart.status != 0 || !apart.text.isEmpty
    }

    private func sharedFolder(of repositoryURL: URL) async throws -> URL {
        let common = try await run(["rev-parse", Self.absolutePaths, "--git-common-dir"], in: repositoryURL)
        try check(common)
        return URL(filePath: try Self.lines(ofPaths: common.text)[0], directoryHint: .isDirectory)
    }

    private static func asideForSubmodules(of worktreeURL: URL, in shared: URL) -> URL {
        shared.appending(path: "yardlet-submodules-" + worktreeURL.lastPathComponent, directoryHint: .isDirectory)
    }

    private func setAsideSubmodules(ofMissing worktreeURL: URL, in shared: URL) throws -> URL? {
        let entries = shared.appending(path: "worktrees", directoryHint: .isDirectory)
        let own = Self.comparablePath(worktreeURL)
        for name in try FileManager.default.contentsOfDirectory(atPath: entries.nativePath) {
            let entry = entries.appending(path: name, directoryHint: .isDirectory)
            guard let text = try? String(contentsOf: entry.appending(path: "gitdir"), encoding: .utf8) else { continue }
            let mark = PathRules.current.url(for: text.trimmingCharacters(in: .whitespacesAndNewlines), in: entry)
            guard Self.comparablePath(mark.deletingLastPathComponent()) == own else { continue }
            let modules = entry.appending(path: "modules", directoryHint: .isDirectory)
            guard try !SubmoduleRepository.stored(in: modules).isEmpty else { return nil }
            let aside = Self.asideForSubmodules(of: worktreeURL, in: shared)
            if SubmoduleRepository.isFolder(aside) {
                try FileManager.default.moveItem(at: aside, to: shared.appending(path: "\(aside.lastPathComponent)-\(UUID().uuidString)"))
            }
            try FileManager.default.moveItem(at: modules, to: aside)
            return modules
        }
        return nil
    }

    private func addAgain(_ worktreeURL: URL, registered: String, add: [String], after failure: Output,
                          in repositoryURL: URL) async throws -> Output {
        let shared = try await sharedFolder(of: repositoryURL)
        let store = try setAsideSubmodules(ofMissing: worktreeURL, in: shared)
        do {
            let removed = try await run(["worktree", "remove", registered], in: repositoryURL)
            if removed.status == 0 { return try await run(add, in: repositoryURL, timeout: checkoutTimeout) }
        } catch {
            await putBackSubmodules(of: worktreeURL, in: shared, to: store)
            throw error
        }
        await putBackSubmodules(of: worktreeURL, in: shared, to: store)
        return failure
    }

    private func putBackSubmodules(of worktreeURL: URL, in shared: URL, to store: URL?) async {
        let aside = Self.asideForSubmodules(of: worktreeURL, in: shared)
        guard let store, SubmoduleRepository.isFolder(aside), SubmoduleRepository.isFolder(store.deletingLastPathComponent()),
              !FileManager.default.fileExists(atPath: store.nativePath) else { return }
        for _ in 0..<Self.triesToPutBack {
            if (try? FileManager.default.moveItem(at: aside, to: store)) != nil { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private static let everyChange = ["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignore-submodules=none"]

    private func settlesLineEnds(of status: Output, in worktreeURL: URL) async -> Bool {
        do {
            let same = try await run(["diff", "--quiet", "--no-ext-diff", "--no-textconv", "--ignore-submodules=none", "HEAD", "--"],
                                     in: worktreeURL)
            guard same.status == 0 else { return false }
            let listed = try await run(["diff-files", "-z", "--no-abbrev", "--ignore-submodules=none"], in: worktreeURL)
            guard listed.status == 0, max(status.text.utf8.count, listed.text.utf8.count) < outputLimit,
                  let rewrites = LineEndRewrites(status: status.text, diff: listed.text),
                  await rewrites.holds(in: worktreeURL) else { return false }
            let added = try await run(["-c", "core.safecrlf=false", "add", "-u"], in: worktreeURL)
            guard added.status == 0 else { return false }
            let left = try await run(Self.everyChange, in: worktreeURL)
            return left.status == 0 && left.text.isEmpty
        } catch {
            return false
        }
    }

    func restore(workspaceURL: URL, repositoryURL: URL?, branch: String?,
                 worktreeName: String? = nil) async -> TaskWorktreeRestoration {
        guard let worktreeURL = worktreeURL(containing: workspaceURL, named: worktreeName) else { return .notNeeded }
        let path = Self.argument(worktreeURL)
        var isLeftover = false
        if FileManager.default.fileExists(atPath: path), !Self.isEmptyFolder(path) {
            isLeftover = await self.isLeftover(worktreeURL, of: repositoryURL)
            guard isLeftover else { return .notNeeded }
        }
        guard let repositoryURL,
              FileManager.default.fileExists(atPath: repositoryURL.path(percentEncoded: false)) else {
            return .repositoryMissing(repositoryURL?.programPath ?? "")
        }
        var leftovers: URL?
        do {
            guard let branch, try await branchExists(branch, in: repositoryURL) else { return .branchMissing(branch) }
            try prepareFolder(for: worktreeURL)
            if isLeftover { leftovers = try setAside(worktreeURL) }
            let add = Self.withoutLargeFileFilter + ["worktree", "add", path, branch]
            var added = try await run(add, in: repositoryURL, timeout: checkoutTimeout)
            if added.status != 0,
               let registered = try await registeredWorktreePaths(in: repositoryURL)[Self.comparablePath(worktreeURL)] {
                added = try await addAgain(worktreeURL, registered: registered, add: add, after: added, in: repositoryURL)
            }
            guard added.status == 0 else {
                putBack(leftovers, to: worktreeURL)
                removeEmptyRepositoryFolder(of: worktreeURL)
                return .failed(message(of: added))
            }
            if let shared = try? await sharedFolder(of: repositoryURL),
               SubmoduleRepository.isFolder(Self.asideForSubmodules(of: worktreeURL, in: shared)) {
                await putBackSubmodules(of: worktreeURL, in: shared, to: try? await storeOfSubmodules(of: worktreeURL))
            }
            _ = await fillLargeFiles(in: worktreeURL)
            guard let leftovers else { return .recreated }
            return .recreatedBeside(leftovers: Self.argument(leftovers))
        } catch {
            putBack(leftovers, to: worktreeURL)
            removeEmptyRepositoryFolder(of: worktreeURL)
            return .failed(error.localizedDescription)
        }
    }

    private static func undeletable(in worktreeURL: URL) async -> String? {
#if os(Windows)
        return await UndeletableFiles.first(in: worktreeURL)
#else
        return nil
#endif
    }

    private func isLeftover(_ worktreeURL: URL, of repositoryURL: URL?) async -> Bool {
#if os(Windows)
        var gitIsDirectory: ObjCBool = false
        let hasGit = FileManager.default.fileExists(atPath: Self.argument(worktreeURL) + "/.git", isDirectory: &gitIsDirectory)
        guard layout.worktreeURL(containing: worktreeURL) != nil, let repositoryURL,
              !hasGit || !gitIsDirectory.boolValue else { return false }
        do {
            guard try await commonDirectory(ofLinked: worktreeURL) == nil else { return false }
            return try await registeredWorktreePaths(in: repositoryURL)[Self.comparablePath(worktreeURL)] == nil
        } catch {
            return false
        }
#else
        return false
#endif
    }

    private func setAside(_ worktreeURL: URL) throws -> URL {
        let folder = worktreeURL.deletingLastPathComponent()
        let free = TaskWorktreeNaming.candidates(for: worktreeURL.lastPathComponent + "-leftover")
            .map { folder.appending(path: $0, directoryHint: .isDirectory) }
            .first { !FileManager.default.fileExists(atPath: $0.nativePath) }
        guard let free else {
            throw TaskWorktreeError.gitFailed(L10n.string("Every worktree name for this task is already taken."))
        }
        try FileManager.default.moveItem(at: worktreeURL, to: free)
        return free
    }

    private func putBack(_ leftovers: URL?, to worktreeURL: URL) {
        guard let leftovers else { return }
        if Self.isEmptyFolder(Self.argument(worktreeURL)) { try? FileManager.default.removeItem(at: worktreeURL) }
        try? FileManager.default.moveItem(at: leftovers, to: worktreeURL)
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
        while let parent = folder.parentFolder {
            if folder.lastPathComponent == name { return folder }
            folder = parent
        }
        return nil
    }

    private static func isEmptyFolder(_ path: String) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty == true
    }

    private func commonDirectory(ofLinked worktreeURL: URL) async throws -> URL? {
        let result = try await run(["rev-parse", Self.absolutePaths, "--show-toplevel",
                                    "--git-common-dir", "--git-dir"], in: worktreeURL)
        guard result.status == 0 else { return nil }
        let lines = try Self.lines(ofPaths: result.text)
        guard lines.count >= 3,
              Self.comparablePath(URL(filePath: lines[0])) == Self.comparablePath(worktreeURL),
              Self.comparablePath(URL(filePath: lines[1])) != Self.comparablePath(URL(filePath: lines[2])) else { return nil }
        return URL(filePath: lines[1], directoryHint: .isDirectory)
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

    private func registeredWorktreePaths(in directory: URL) async throws -> [String: String] {
        let result = try await run(["worktree", "list", "--porcelain"], in: directory)
        try check(result)
        return Dictionary(result.text.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("worktree ") else { return nil }
            let path = String(line.dropFirst("worktree ".count))
            return (Self.comparablePath(URL(filePath: path)), path)
        }, uniquingKeysWith: { first, _ in first })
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
        for name in contents { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        _ = FileLinks.removeEmptyFolder(at: Self.argument(folder))
    }

    private static func argument(_ url: URL) -> String {
        ProjectSidebarPresentation.displayPath(for: url)
    }

    static func comparablePath(_ url: URL) -> String {
        var existing = URL(filePath: ProjectSidebarPresentation.normalizedPath(for: url))
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path(percentEncoded: false)), let parent = existing.parentFolder {
            missing.insert(existing.lastPathComponent, at: 0)
            existing = parent
        }
        var resolved = existing.path(percentEncoded: false)
        if let real = CanonicalPath.resolve(resolved) { resolved = real }
        return PathRules.current.key(([resolved == "/" ? "" : resolved] + missing).joined(separator: "/"))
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
        guard !message.isEmpty else { return L10n.format("Git exited with status %d.", output.status) }
        return GitFailureWords.of(output.errorText, shown: message) ?? message
    }

    private func firstLine(_ text: String) -> String {
        String(text.prefix { !$0.isNewline })
    }

    static func metAHalfMadeWorktree(_ errorText: String) -> Bool {
        errorText.range(of: #"worktrees/[^/\n]+/commondir"#, options: .regularExpression) != nil
    }

    private func run(_ arguments: [String], in directory: URL, timeout: Duration? = nil,
                     limit: Int? = nil) async throws -> Output {
        var tries = Self.triesBesideAHalfMadeWorktree
        while true {
            let output = try await runOnce(arguments, in: directory, timeout: timeout, limit: limit)
            tries -= 1
            guard output.status != 0, tries > 0, Self.metAHalfMadeWorktree(output.errorText) else { return output }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func runOnce(_ arguments: [String], in directory: URL, timeout: Duration?,
                         limit: Int?) async throws -> Output {
        let deadline = ContinuousClock.now + (timeout ?? self.timeout)
        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: "nhc-worktree-\(UUID().uuidString).out")
        let errorURL = outputURL.deletingPathExtension().appendingPathExtension("err")
        defer {
            TemporaryItem.remove(outputURL)
            TemporaryItem.remove(errorURL)
        }
        let outputHandle = try TemporaryItem.makeForOutput(outputURL)
        defer { try? outputHandle.close() }
        let errorHandle = try TemporaryItem.makeForOutput(errorURL)
        defer { try? errorHandle.close() }

        executableURL = GitExecutableLocator.current(executableURL)
        let process = Process()
        process.executableURL = executableURL
        process.currentDirectoryURL = directory
        process.arguments = ["-c", "core.hooksPath=/dev/null"] + arguments
        process.environment = GitExecutableLocator.environment(
            for: executableURL,
            overrides: ["GIT_PAGER": "cat", "PAGER": "cat"]
        ).merging(environment) { _, new in new }
        process.standardInput = FileHandle.childNullDevice()
        process.standardOutput = outputHandle
        process.standardError = errorHandle
        let exit: ProcessExit
        do {
            exit = try ProcessExit(running: process)
        } catch {
            guard DiskLook.holdsFolder(directory) else {
                throw TaskWorktreeError.gitFailed(UnreachableFolder(folder: directory).localizedDescription)
            }
            let isMissing = GitExecutableLocator.isMissing(executableURL)
            throw TaskWorktreeError.gitFailed(isMissing ? HostWords.gitMissing : error.localizedDescription)
        }
        do {
            while !exit.hasEnded {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    NativeProcessTree.terminate(process: process)
                    throw TaskWorktreeError.timedOut
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        } catch {
            if !exit.hasEnded { NativeProcessTree.terminate(process: process) }
            throw error
        }
        let outputReader = try FileHandle(forReadingFrom: outputURL)
        defer { try? outputReader.close() }
        let errorReader = try FileHandle(forReadingFrom: errorURL)
        defer { try? errorReader.close() }
        return Output(
            text: String(decoding: try outputReader.read(upToCount: limit ?? outputLimit) ?? Data(), as: UTF8.self),
            errorText: PrintedErrors.text(try errorReader.read(upToCount: 64 * 1024) ?? Data()),
            status: exit.status
        )
    }
}
