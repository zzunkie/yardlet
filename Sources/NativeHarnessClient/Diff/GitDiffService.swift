import Foundation

actor GitDiffService {
    private let outputLimit = 2 * 1024 * 1024
    private let processTimeout: Duration
    private var executableURL: URL
    private let arguments: [String]?
    private let argumentLimit: Int
    private let pause: @Sendable (Duration) async throws -> Void
    private let parser = UnifiedDiffParser()
    private static let changeTimeout = Duration.seconds(600)
    private static let newFileLimit = 20_000
    private static let nameLimit = 256 * 1024 * 1024
    private static let withoutRefresh = ["-c", "core.quotePath=false", "-c", "diff.autoRefreshIndex=false"]
    private static let plainDiff = withoutRefresh + ["-c", "diff.suppressBlankEmpty=false", "diff", "--no-ext-diff",
                                    "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/", "--submodule=short",
                                    "--unified=3"]

    init(
        processTimeout: Duration = PathRules.current.isWindows ? .seconds(30) : .seconds(10),
        executableURL: URL = GitExecutableLocator.preferredURL(),
        arguments: [String]? = nil,
        argumentLimit: Int = PathRules.current.isWindows ? 24_000 : 500_000,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.pause = pause
        self.argumentLimit = argumentLimit
        self.processTimeout = processTimeout
        self.executableURL = executableURL
        self.arguments = arguments
    }

    func load(workspaceURL: URL, target: GitDiffTarget = .unstaged) async throws -> DiffSnapshot {
        let deadline = ContinuousClock.now + processTimeout
        if let arguments {
            let result = try await read(workspaceURL: workspaceURL, arguments: arguments, deadline: deadline)
            try check(result, allowed: [0])
            return parser.parse(result.text, isTruncated: result.isTruncated)
        }
        let root = try await repositoryRoot(of: workspaceURL, deadline: deadline)
        let comparison: [String]
        switch target {
        case .unstaged:
            comparison = ["--ours"]
        case .staged:
            comparison = ["--cached", "--diff-filter=u"]
        case let .commit(hash):
            let parents = try await read(
                workspaceURL: root,
                arguments: ["rev-list", "--parents", "-n", "1", "--end-of-options", hash, "--"],
                deadline: deadline
            )
            try check(parents, allowed: [0])
            let base: String
            if let parent = parents.text.split(whereSeparator: \.isWhitespace).dropFirst().first {
                base = String(parent)
            } else {
                base = try await emptyTree(in: root, deadline: deadline)
            }
            comparison = ["--end-of-options", base, hash, "--"]
        case let .branch(base):
            comparison = ["--end-of-options", "\(base)...HEAD", "--"]
        }
        let diff: Output
        var unreadable: [String] = []
        if target == .unstaged {
            (diff, unreadable) = try await workingDiff(Self.plainDiff, of: comparison, in: root, deadline: deadline,
                                                       stopsWhenFull: true)
        } else {
            diff = try await read(workspaceURL: root, arguments: Self.plainDiff + comparison, deadline: deadline,
                                  letters: .patch, stopsWhenFull: true)
        }
        try check(diff, allowed: [0])
        if target == .staged {
            let read = parser.parse(diff.text, isTruncated: diff.isTruncated)
            guard read.files.contains(where: { $0.newPath.map { isUnreadable($0, in: root) } ?? false }) else { return read }
            return try await stagedDiff(comparison, in: root, deadline: deadline)
        }
        var text = diff.text + unreadable.map { UnifiedDiffParser.unreadable($0, isNew: false) }.joined()
        var truncated = diff.isTruncated
        if target == .unstaged && !truncated {
            let listing = try await read(
                workspaceURL: root,
                arguments: ["ls-files", "--others", "--exclude-standard", "-z"],
                deadline: deadline
            )
            try check(listing, allowed: [0])
            var paths = listing.text.components(separatedBy: "\0")
            if paths.last == "" { paths.removeLast() }
            else if listing.isTruncated { paths.removeLast() }
            var seen: Set<String> = []
            paths = paths.filter { !$0.isEmpty && !$0.hasSuffix("/") && seen.insert($0).inserted }
            truncated = listing.isTruncated || paths.count > Self.newFileLimit
            if !paths.isEmpty {
                do {
                    let listed = Array(paths.prefix(Self.newFileLimit))
                    let (added, unreadable) = try await leavingOutUnreadable(in: root, among: { listed }) { left in
                        try await newFiles(listed.filter { !left.contains($0) }, in: root, deadline: deadline)
                    }
                    try check(added, allowed: [0])
                    let words = added.text + unreadable.map { UnifiedDiffParser.unreadable($0, isNew: true) }.joined()
                    let remaining = max(0, outputLimit - text.utf8.count)
                    if added.isTruncated || words.utf8.count > remaining { truncated = true }
                    text += UnifiedDiffParser.wholeLines(of: words, bytes: remaining)
                } catch GitDiffServiceError.timedOut {
                    truncated = true
                }
            }
            if truncated, text.isEmpty { throw GitDiffServiceError.timedOut }
        }
        return parser.parse(text, isTruncated: truncated)
    }

    private func newFiles(_ paths: [String], in root: URL, deadline: ContinuousClock.Instant) async throws -> Output {
        let index = FileManager.default.temporaryDirectory.appending(path: "nhc-index-\(UUID().uuidString)")
        defer {
            for file in [index, index.appendingPathExtension("lock")] { TemporaryItem.remove(file) }
        }
        let tree = try await emptyTree(in: root, deadline: deadline)
        let entries = paths.map { "100644 \(tree) 0\t\($0)\0" }.joined()
        let own = ["-c", "core.splitIndex=false", "-c", "core.ignoreStat=false"]
        let listed = try await read(workspaceURL: root, arguments: own + ["update-index", "-z", "--index-info"],
                                    deadline: deadline, index: index, input: Data(entries.utf8))
        try check(listed, allowed: [0])
        return try await read(workspaceURL: root, arguments: own + Self.plainDiff + [tree, "--"], deadline: deadline,
                              index: index, letters: .patch, stopsWhenFull: true, keepsPart: true)
    }

    private func workingDiff(_ command: [String], of comparison: [String], in root: URL,
                             deadline: ContinuousClock.Instant,
                             stopsWhenFull: Bool = false) async throws -> (Output, unreadable: [String]) {
        try await leavingOutUnreadable(in: root, among: {
            let names = Self.withoutRefresh + ["diff", "--no-ext-diff", "--no-renames", "--name-only", "-z"]
            let named = try await read(workspaceURL: root, arguments: names + comparison + ["--"], deadline: deadline)
            return named.status == 0 ? named.text.split(separator: "\0").map(String.init) : []
        }, read: { left in
            try await read(workspaceURL: root, arguments: command + comparison + ["--"], deadline: deadline,
                           leavingOut: left, letters: .patch, stopsWhenFull: stopsWhenFull)
        })
    }

    private func leavingOutUnreadable(in root: URL, among candidates: () async throws -> [String],
                                      read: ([String]) async throws -> Output) async throws -> (Output, unreadable: [String]) {
        var output = try await read([]), unreadable: [String] = []
        guard output.status == Self.fatal else { return (output, []) }
        var others = try await candidates()
        while output.status == Self.fatal {
            let named = output.errorText.split(whereSeparator: \.isNewline).last { $0.hasPrefix(Self.cannotHash) }
                .map { String($0.dropFirst(Self.cannotHash.count)) }
            let found = others.filter { $0 == named || isUnreadable($0, in: root) }
            guard !found.isEmpty else { break }
            unreadable += found
            others.removeAll(where: found.contains)
            output = try await read(unreadable)
        }
        return (output, unreadable)
    }

    private func isUnreadable(_ path: String, in root: URL) -> Bool {
        let file = root.appending(path: path)
        var isFolder: ObjCBool = false
        let isFound = FileManager.default.fileExists(atPath: file.nativePath, isDirectory: &isFolder)
        guard !isFolder.boolValue else { return false }
        do {
            try FileHandle(forReadingFrom: file).close()
            return false
        } catch {
            return isFound || (error as? CocoaError)?.code == .fileReadNoPermission
        }
    }

    private func stagedDiff(_ comparison: [String], in root: URL, deadline: ContinuousClock.Instant) async throws -> DiffSnapshot {
        let place = try await read(workspaceURL: root, arguments: ["rev-parse", "--absolute-git-dir"], deadline: deadline)
        try check(place, allowed: [0])
        let folder = FileManager.default.temporaryDirectory.appending(path: "nhc-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { TemporaryItem.remove(folder) }
        let diff = try await read(workspaceURL: folder, arguments: ["--git-dir=" + firstLine(place.text), "--work-tree=."]
            + Self.plainDiff + comparison, deadline: deadline, letters: .patch, stopsWhenFull: true)
        try check(diff, allowed: [0])
        return parser.parse(diff.text, isTruncated: diff.isTruncated)
    }

    private func emptyTree(in root: URL, deadline: ContinuousClock.Instant) async throws -> String {
        let tree = try await read(workspaceURL: root, arguments: ["hash-object", "-t", "tree", "/dev/null"], deadline: deadline)
        try check(tree, allowed: [0])
        return firstLine(tree.text)
    }

    func uncommittedFileCount(workspaceURL: URL) async throws -> Int {
        try await statusLineCount(workspaceURL, deadline: ContinuousClock.now + processTimeout)
    }

    func leftWork(workspaceURL: URL, worktreeLimit: Int = 24) async throws -> GitLeftWork {
        let deadline = ContinuousClock.now + processTimeout
        let root = try await repositoryRoot(of: workspaceURL, deadline: deadline)
        var work = GitLeftWork()
        work.uncommittedFiles = try await statusLineCount(root, deadline: deadline)

        let ahead = try await read(workspaceURL: root, arguments: ["rev-list", "--count", "@{upstream}..HEAD"],
                                   deadline: deadline)
        if ahead.status == 0 { work.unpushedCommits = Int(firstLine(ahead.text)) ?? 0 }

        let remoteHead = try await read(workspaceURL: root, arguments: ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"],
                                        deadline: deadline)
        var candidates = ["refs/heads/main", "refs/heads/master"]
        if remoteHead.status == 0, firstLine(remoteHead.text).hasPrefix("refs/") {
            candidates.insert(firstLine(remoteHead.text), at: 0)
        }
        let listing = try await read(workspaceURL: root, arguments: ["for-each-ref", "--format=%(refname)"] + candidates,
                                     deadline: deadline)
        let existing = Set(listing.text.split(separator: "\n").map(String.init))
        let base = candidates.first(where: existing.contains)

        let worktrees = try await read(workspaceURL: root, arguments: ["worktree", "list", "--porcelain"], deadline: deadline)
        try check(worktrees, allowed: [0])
        let linked = worktrees.text.components(separatedBy: "\n\n").dropFirst().compactMap { block -> (URL, String)? in
            var path: String?, head: String?
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
                if line.hasPrefix("HEAD ") { head = String(line.dropFirst("HEAD ".count)) }
                if line.hasPrefix("prunable") || line == "bare" { return nil }
            }
            guard let path, let head, FileManager.default.fileExists(atPath: path) else { return nil }
            return (URL(filePath: path, directoryHint: .isDirectory), head)
        }
        for (folder, head) in linked.prefix(worktreeLimit) {
            if let base {
                let merged = try await read(workspaceURL: root, arguments: ["merge-base", "--is-ancestor", head, base],
                                            deadline: deadline)
                if merged.status == 1 { work.openWorktrees += 1; continue }
            }
            if (try? await statusLineCount(folder, deadline: deadline)) ?? 0 > 0 { work.openWorktrees += 1 }
        }
        return work
    }

    private func statusLineCount(_ folder: URL, deadline: ContinuousClock.Instant) async throws -> Int {
        let result = try await read(
            workspaceURL: folder,
            arguments: ["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=normal"],
            deadline: deadline
        )
        try check(result, allowed: [0])
        let entries = LineEndRewrites.entries(in: result.text)
        let count = entries.count, modified = LineEndRewrites.modifiedPaths(among: entries)
        guard !modified.isEmpty else { return count }
        do {
            let numstat = Self.withoutRefresh + ["-c", "diff.relative=false", "diff", "--numstat", "-z", "--no-renames",
                                                 "--ignore-submodules=none", "--no-ext-diff", "--no-textconv", "--"]
            let named = try await read(workspaceURL: folder, arguments: numstat, deadline: deadline)
            guard named.status == 0, !named.isTruncated, !result.isTruncated else { return count }
            let changed = named.text.split(separator: "\0").compactMap { line -> [UInt8]? in
                let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                return fields.count == 3 ? Array(fields[2].utf8) : nil
            }
            return count - modified.subtracting(changed).count
        } catch GitDiffServiceError.timedOut {
            return count
        }
    }

    func repositories(containing roots: [URL]) async throws -> [URL] {
        var repositories: [URL] = []
        for root in roots {
            do {
                let repository = try await repositoryRoot(of: root, deadline: ContinuousClock.now + processTimeout)
                if !repositories.contains(where: { Project.isSamePath($0, repository) }) { repositories.append(repository) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        return repositories
    }

    func recentCommits(workspaceURL: URL, limit: Int = 50) async throws -> [GitCommitSummary] {
        let deadline = ContinuousClock.now + processTimeout
        let root = try await repositoryRoot(of: workspaceURL, deadline: deadline)
        let head = try await read(
            workspaceURL: root,
            arguments: ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"],
            deadline: deadline
        )
        try check(head, allowed: [0, 1])
        guard head.status == 0 else { return [] }
        let log = try await read(
            workspaceURL: root,
            arguments: ["log", "-z", "-n", String(limit), "--no-color", "--no-show-signature",
                        "--format=%H%x1f%h%x1f%at%x1f%s", "HEAD", "--"],
            deadline: deadline
        )
        try check(log, allowed: [0])
        return log.text.split(separator: "\0").compactMap { record in
            let fields = record.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, let seconds = TimeInterval(fields[2]) else { return nil }
            return GitCommitSummary(
                id: String(fields[0]),
                shortID: String(fields[1]),
                subject: String(fields[3]),
                date: Date(timeIntervalSince1970: seconds)
            )
        }
    }

    func baseBranch(workspaceURL: URL) async throws -> GitBaseBranch {
        let deadline = ContinuousClock.now + processTimeout
        let root = try await repositoryRoot(of: workspaceURL, deadline: deadline)
        var candidates = ["refs/heads/main", "refs/heads/master"]
        let remoteHead = try await read(
            workspaceURL: root,
            arguments: ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"],
            deadline: deadline
        )
        let remoteTarget = firstLine(remoteHead.text)
        if remoteHead.status == 0, remoteTarget.hasPrefix("refs/") { candidates.insert(remoteTarget, at: 0) }
        let listing = try await read(
            workspaceURL: root,
            arguments: ["for-each-ref", "--format=%(refname)"] + candidates,
            deadline: deadline
        )
        try check(listing, allowed: [0])
        let existing = Set(listing.text.split(separator: "\n").map(String.init))
        guard let base = candidates.first(where: existing.contains) else { return .missing }
        let head = try await read(
            workspaceURL: root,
            arguments: ["symbolic-ref", "--quiet", "HEAD"],
            deadline: deadline
        )
        try check(head, allowed: [0, 1])
        if head.status == 0, branchName(firstLine(head.text)) == branchName(base) { return .current }
        return .found(base)
    }

    func branches(workspaceURL: URL) async throws -> [String] {
        let deadline = ContinuousClock.now + processTimeout
        let root = try await repositoryRoot(of: workspaceURL, deadline: deadline)
        let result = try await read(workspaceURL: root, arguments: ["for-each-ref", "--format=%(refname:short)", "refs/heads", "refs/remotes"], deadline: deadline)
        try check(result, allowed: [0])
        return result.text.split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/HEAD") }
    }

    func mutate(_ action: GitMutation, workspaceURL: URL, expected: DiffSnapshot) async throws {
        try await mutate(action, workspaceURL: workspaceURL, expected: expected, authorizing: {})
    }

    func mutate(_ action: GitMutation, workspaceURL: URL, expected: DiffSnapshot,
                authorizing authorize: @Sendable () throws -> Void) async throws {
        guard !expected.isTruncated, !expected.isEmpty else { throw GitDiffServiceError.changedSinceReview }
        let target: GitDiffTarget = action == .unstage ? .staged : .unstaged
        let deadline = ContinuousClock.now + max(processTimeout, Self.changeTimeout)
        let root = try await repositoryRoot(of: workspaceURL, deadline: deadline)
        let written = action == .discard
            ? Self.written(expected.files.filter { $0.oldPath != $0.newPath }.compactMap(\.newPath), in: root) : [:]
        let fresh = try await load(workspaceURL: workspaceURL, target: target)
        guard fresh == expected else { throw GitDiffServiceError.changedSinceReview }
        var taken = Self.spellings(of: expected.files.filter(\.isConflicted).map(\.path))
        let files = action == .discard ? expected.discardableFiles : expected.changeableFiles
        if files.isEmpty, let kept = expected.changeableFiles.first { throw GitDiffServiceError.submoduleStays(kept.path) }
        let paths = files.flatMap { [$0.isCopy ? nil : $0.oldPath, $0.newPath].compactMap { $0 } }
            .filter { taken.insert(Array($0.utf8)).inserted }.sorted()
        guard !paths.isEmpty else { throw GitDiffServiceError.changedSinceReview }
        for path in paths {
            let parts = PathRules.current.names(path)
            guard PathRules.current.isRelative(path), !path.contains("\0"), !parts.isEmpty,
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw GitDiffServiceError.changedSinceReview }
            var parent = root
            for part in parts.dropLast() {
                parent.append(path: String(part))
                if (try? parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
                    || action == .discard && FileLinks.destination(at: parent.nativePath) != nil {
                    throw GitDiffServiceError.changedSinceReview
                }
            }
        }
        @Sendable func isAsReviewed() async throws -> Bool {
            try await load(workspaceURL: workspaceURL, target: target) == expected
        }
        @Sendable func remainAsReviewed(_ left: [String], removing new: Set<[UInt8]>) async throws -> Bool {
            let now = try await load(workspaceURL: workspaceURL, target: target)
            let found = Self.changes(in: now), reviewed = Self.changes(in: expected)
            return !now.isTruncated && left.allSatisfy { path in
                let name = Array(path.utf8)
                return found[name].map { $0.isSubset(of: reviewed[name] ?? []) } ?? !new.contains(name)
            }
        }
        switch action {
        case .stage:
            try await change(paths, with: ["add", "--all"], in: root, deadline: deadline, while: isAsReviewed,
                             authorizing: authorize)
        case .unstage:
            let head = try await read(workspaceURL: root, arguments: ["rev-parse", "--verify", "HEAD"], deadline: deadline)
            if head.status == 0 {
                try await change(paths, with: ["reset", "--quiet"], at: "HEAD", in: root,
                                 deadline: deadline, while: isAsReviewed, authorizing: authorize)
            } else {
                try await change(paths, with: ["rm", "--cached", "--force", "--quiet", "--ignore-unmatch"], in: root,
                                 deadline: deadline, while: isAsReviewed, authorizing: authorize)
            }
        case .discard:
            if let path = files.lazy.compactMap({ Self.pathNowAFolder($0, in: root) }).first {
                throw GitDiffServiceError.commandFailed(code: 1, message: "\(path) is a directory")
            }
            let indexed = try await names(["ls-files", "--cached", "-z"], in: root, deadline: deadline)
            var tracked = Self.spellings(of: indexed).intersection(Self.spellings(of: paths))
            let named = try await read(workspaceURL: root, arguments: ["diff", "--no-ext-diff", "--no-renames", "--name-only",
                                                                       "--diff-filter=A", "-z"], deadline: deadline)
            try check(named, allowed: [0])
            let announced = tracked.intersection(Self.spellings(of: named.text.split(separator: "\0").map(String.init)))
            let leaving = try await names(["diff", "--cached", "--no-ext-diff", "--no-renames", "--name-only",
                                           "--diff-filter=D", "-z"], in: root, deadline: deadline)
            let new = paths.filter { !tracked.contains(Array($0.utf8)) || announced.contains(Array($0.utf8)) }
            let removed = Self.spellings(of: new)
            try Self.refuseTracked(among: new, names: indexed + leaving, in: root)
            if !announced.isEmpty {
                try await change(paths.filter { announced.contains(Array($0.utf8)) },
                                 with: ["rm", "--cached", "--force", "--quiet", "--ignore-unmatch"], in: root, deadline: deadline,
                                 while: { try await remainAsReviewed(paths, removing: removed) }, authorizing: authorize)
                tracked.subtract(announced)
            }
            let trackedPaths = paths.filter { tracked.contains(Array($0.utf8)) }
            if !trackedPaths.isEmpty {
                try await change(trackedPaths, with: ["restore", "--worktree"], in: root, deadline: deadline,
                                 while: { try await remainAsReviewed(paths, removing: removed) }, authorizing: authorize)
            }
            var left = new[...], known = written, hasWaited = false, patience = ChangePatience()
            while let path = left.first {
                let file = root.appending(path: path)
                try authorize()
                do {
                    let values = try file.resourceValues(forKeys: FileState.keys.union([.isRegularFileKey, .isSymbolicLinkKey]))
                    guard values.isRegularFile == true || values.isSymbolicLink == true else {
                        throw GitDiffServiceError.changedSinceReview
                    }
                    if !hasWaited, known[Array(path.utf8)] == FileState(values) {
                        try FileManager.default.removeItem(at: file)
                        left.removeFirst()
                        patience = ChangePatience()
                        continue
                    }
                } catch {
                    guard !(error is GitDiffServiceError), PathRules.current.isWindows, let wait = patience.next() else { throw error }
                    try await pause(wait)
                    hasWaited = true
                    continue
                }
                guard hasWaited || patience.next() != nil else { throw GitDiffServiceError.changedSinceReview }
                hasWaited = false
                known = Self.written(left, in: root)
                guard try await remainAsReviewed(Array(left), removing: removed) else { throw GitDiffServiceError.changedSinceReview }
            }
        }
    }

    private func names(_ command: [String], in root: URL, deadline: ContinuousClock.Instant) async throws -> [String] {
        let listed = try await read(workspaceURL: root, arguments: command, deadline: deadline, limit: Self.nameLimit)
        try check(listed, allowed: [0])
        guard !listed.isTruncated else { throw GitDiffServiceError.tooManyNames }
        return listed.text.split(separator: "\0").map(String.init)
    }

    private static func refuseTracked(among paths: [String], names: [String], in root: URL) throws {
        guard !paths.isEmpty else { return }
        let given = spellings(of: paths), spellings = Dictionary(grouping: paths, by: anyCase)
        for name in names where !given.contains(Array(name.utf8)) {
            for path in spellings[anyCase(name)] ?? [] {
                let kept = FileLinks.identity(at: root.appending(path: name).nativePath)
                let removed = FileLinks.identity(at: root.appending(path: path).nativePath)
                if kept == .missing { continue }
                if case .file = kept, case .file = removed, kept != removed { continue }
                throw GitDiffServiceError.trackedAs(path, name: name)
            }
        }
    }

    private static func spellings(of names: [String]) -> Set<[UInt8]> { Set(names.map { Array($0.utf8) }) }

    private static func anyCase(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.uppercased().lowercased()
    }

    private static func pathNowAFolder(_ file: DiffFile, in root: URL) -> String? {
        guard !file.isCopy, let path = file.oldPath, path != file.newPath else { return nil }
        let place = root.appending(path: path).nativePath
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: place, isDirectory: &isFolder), isFolder.boolValue,
              PathRules.current.isWindows || FileLinks.destination(at: place) == nil else { return nil }
        return path
    }

    private func portions(of paths: [String]) -> [[String]] {
        var portions: [[String]] = [], length = 0
        for path in paths {
            let added = path.utf8.count + 3
            if portions.isEmpty || length + added > argumentLimit {
                portions.append([])
                length = 0
            }
            portions[portions.count - 1].append(path)
            length += added
        }
        return portions
    }

    private func change(_ paths: [String], with command: [String], at revision: String? = nil, in root: URL,
                        deadline: ContinuousClock.Instant, while isAsReviewed: @Sendable () async throws -> Bool,
                        authorizing authorize: @Sendable () throws -> Void) async throws {
        let revision = revision.map { [$0] } ?? [], portions = portions(of: paths)
        if portions.count > 1 {
            let list = FileManager.default.temporaryDirectory.appending(path: "nhc-paths-\(UUID().uuidString).txt")
            defer { TemporaryItem.remove(list) }
            try Data(paths.map { $0 + "\0" }.joined().utf8).write(to: list)
            let listed = command + ["--pathspec-from-file=" + list.nativePath, "--pathspec-file-nul"]
            let result = try await patiently(listed + (revision.isEmpty ? [] : revision + ["--"]), in: root, deadline: deadline,
                                             while: isAsReviewed, authorizing: authorize)
            guard result.status == Self.unknownOption else { return try check(result, allowed: [0]) }
        }
        for portion in portions {
            try check(try await patiently(command + revision + ["--"] + portion, in: root, deadline: deadline,
                                          while: isAsReviewed, authorizing: authorize), allowed: [0])
        }
    }

    private func patiently(_ arguments: [String], in root: URL, deadline: ContinuousClock.Instant,
                           while isAsReviewed: @Sendable () async throws -> Bool,
                           authorizing authorize: @Sendable () throws -> Void) async throws -> Output {
        var patience = ChangePatience()
        while true {
            try authorize()
            let result = try await read(workspaceURL: root, arguments: arguments, deadline: deadline)
            guard result.status != 0 else { return result }
            let lock = GitLeftLock.path(in: result.errorText)
            guard lock != nil || Self.isHeld(result.errorText) else { return result }
            repeat {
                guard let wait = patience.next() else { return result }
                try await pause(wait)
            } while lock.map { FileManager.default.fileExists(atPath: $0) } ?? false
            guard try await isAsReviewed() else { throw GitDiffServiceError.changedSinceReview }
        }
    }

    private struct ChangePatience {
        private var waits: ArraySlice<Duration> = [50, 100, 200, 400, 400, 400, 400].map { .milliseconds($0) }[...]
        private var end: ContinuousClock.Instant?

        mutating func next() -> Duration? {
            let now = ContinuousClock.now, last = end ?? now + .seconds(2)
            end = last
            return now < last ? waits.popFirst() : nil
        }
    }

    private struct FileState: Equatable {
        static let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        private let size: Int?
        private let date: Date?

        init(_ values: URLResourceValues) {
            size = values.fileSize
            date = values.contentModificationDate
        }
    }

    private static func written(_ paths: some Sequence<String>, in root: URL) -> [[UInt8]: FileState] {
        var written: [[UInt8]: FileState] = [:]
        for path in paths {
            guard let values = try? root.appending(path: path).resourceValues(forKeys: FileState.keys) else { continue }
            written[Array(path.utf8)] = FileState(values)
        }
        return written
    }

    private static func changes(in snapshot: DiffSnapshot) -> [[UInt8]: Set<[String]>] {
        var changes: [[UInt8]: Set<[String]>] = [:]
        for file in snapshot.files {
            for name in spellings(of: [file.oldPath, file.newPath].compactMap { $0 }) {
                changes[name, default: []].insert(file.lines.map(\.text))
            }
        }
        return changes
    }

    private static func isHeld(_ message: String) -> Bool {
        PathRules.current.isWindows && message.contains("unable to unlink old")
    }

    private static let unknownOption: Int32 = 129
    private static let fatal: Int32 = 128
    private static let cannotHash = "fatal: cannot hash "

    private func branchName(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/origin/"] where ref.hasPrefix(prefix) {
            return String(ref.dropFirst(prefix.count))
        }
        return ref
    }

    func changeSummary(workspaceURL: URL) async throws -> GitChangeSummary {
        let deadline = ContinuousClock.now + processTimeout
        let root = try await repositoryRoot(of: workspaceURL, deadline: deadline)
        let numstat = Self.withoutRefresh + ["diff", "--numstat", "--no-ext-diff", "--no-textconv", "--no-color"]
        var summary: GitChangeSummary
        let (head, unreadable) = try await workingDiff(numstat, of: ["HEAD"], in: root, deadline: deadline)
        if head.status == 0 {
            summary = GitChangeSummary(numstat: try await withoutTouchedBinaries(head.text, in: root, deadline: deadline))
            summary.changedFiles += unreadable.count
        } else {
            let staged = try await read(workspaceURL: root, arguments: numstat + ["--cached", "--"], deadline: deadline)
            try check(staged, allowed: [0])
            let (unstaged, unreadable) = try await workingDiff(numstat, of: [], in: root, deadline: deadline)
            try check(unstaged, allowed: [0])
            let changed = try await withoutTouchedBinaries(unstaged.text, in: root, deadline: deadline)
            summary = GitChangeSummary(numstat: ([staged.text, changed] + unreadable.map { "-\t-\t" + $0 }).joined(separator: "\n"))
        }
        let listing = try await read(workspaceURL: root, arguments: ["ls-files", "--others", "--exclude-standard", "-z"],
                                     deadline: deadline)
        try check(listing, allowed: [0])
        summary.untrackedFiles = listing.text.split(separator: "\0").count { !$0.hasSuffix("/") }
        return summary
    }

    private func withoutTouchedBinaries(_ numstat: String, in root: URL, deadline: ContinuousClock.Instant) async throws -> String {
        let mark = "-\t-\t"
        let lines = numstat.split(whereSeparator: \.isNewline)
        guard lines.contains(where: { $0.hasPrefix(mark) }) else { return numstat }
        let status = try await read(workspaceURL: root, arguments: ["status", "--porcelain=v1", "-z", "--untracked-files=no"],
                                    deadline: deadline)
        guard status.status == 0, !status.isTruncated else { return numstat }
        let changed = Set(status.text.split(separator: "\0").flatMap { [String($0), String($0.dropFirst(3))] })
        return lines.filter { line in
            guard line.hasPrefix(mark) else { return true }
            let path = UnifiedDiffParser.unquote(String(line.dropFirst(mark.count)))
            return path.contains(" => ") || changed.contains(path)
        }.joined(separator: "\n")
    }

    func fileText(workspaceURL: URL, revision: String, path: String) async throws -> String? {
        let deadline = ContinuousClock.now + processTimeout
        let root = try await repositoryRoot(of: workspaceURL, deadline: deadline)
        let result = try await read(workspaceURL: root, arguments: ["cat-file", "blob", "\(revision):\(path)"],
                                    deadline: deadline, letters: .file)
        if result.status == 128 { return nil }
        try check(result, allowed: [0])
        return result.isTruncated ? nil : result.text
    }

    func repositoryRoot(workspaceURL: URL) async throws -> URL {
        try await repositoryRoot(of: workspaceURL, deadline: ContinuousClock.now + processTimeout)
    }

    private func repositoryRoot(of workspaceURL: URL, deadline: ContinuousClock.Instant) async throws -> URL {
        let result = try await read(workspaceURL: workspaceURL, arguments: ["rev-parse", "--show-toplevel"], deadline: deadline)
        if result.status == 128 { throw Self.refusal(result.errorText) }
        try check(result, allowed: [0])
        let answered = URL(filePath: result.text.hasSuffix("\n") ? String(result.text.dropLast()) : result.text)
        guard Self.isShareOfDrive(answered, from: workspaceURL) else { return answered }
        let up = try await read(workspaceURL: workspaceURL, arguments: ["rev-parse", "--show-cdup"], deadline: deadline)
        let root = up.status == 0 ? Self.root(answered: answered, cdup: firstLine(up.text), from: workspaceURL) : answered
        return FileManager.default.fileExists(atPath: root.appending(path: ".git").nativePath) ? root : answered
    }

    static func root(answered: URL, cdup: String, from workspaceURL: URL, rules: PathRules = .current) -> URL {
        let steps = cdup.split(separator: "/")
        guard isShareOfDrive(answered, from: workspaceURL, rules: rules), steps.allSatisfy({ $0 == ".." }) else { return answered }
        var folder = rules.path(of: workspaceURL)
        for _ in steps {
            guard let parent = rules.parent(of: folder) else { return answered }
            folder = parent
        }
        return URL(filePath: folder, directoryHint: .isDirectory)
    }

    private static func isShareOfDrive(_ answered: URL, from workspaceURL: URL, rules: PathRules = .current) -> Bool {
        rules.isNetworkOrDevice(rules.path(of: answered)) && !rules.isNetworkOrDevice(rules.path(of: workspaceURL))
    }

    static func refusal(_ words: String) -> GitDiffServiceError {
        let allowing = words.split(whereSeparator: \.isNewline).first { $0.contains("--add safe.directory ") }
        return allowing.map { .anotherOwner(allowing: $0.trimmingCharacters(in: .whitespaces)) } ?? .notARepository
    }

    private struct Output {
        let text: String
        let errorText: String
        let isTruncated: Bool
        let status: Int32
    }

    private func check(_ result: Output, allowed: Set<Int32>) throws {
        guard allowed.contains(result.status) else {
            let message = result.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitDiffServiceError.commandFailed(
                code: result.status,
                message: message.isEmpty ? result.text.trimmingCharacters(in: .whitespacesAndNewlines) : message
            )
        }
    }

    private func firstLine(_ text: String) -> String {
        String(text.prefix { !$0.isNewline })
    }

    private func read(workspaceURL: URL, arguments: [String], deadline: ContinuousClock.Instant, index: URL? = nil,
                      input: Data? = nil, leavingOut paths: [String] = [], letters: DiffLetters = .words,
                      stopsWhenFull: Bool = false, keepsPart: Bool = false, limit: Int? = nil) async throws -> Output {
        let outputLimit = limit ?? self.outputLimit
        let temporaryURL = FileManager.default.temporaryDirectory
            .appending(path: "nhc-diff-\(UUID().uuidString).txt")
        let errorURL = temporaryURL.deletingPathExtension().appendingPathExtension("err")
        defer {
            TemporaryItem.remove(temporaryURL)
            TemporaryItem.remove(errorURL)
        }
        let fileHandle = try TemporaryItem.makeForOutput(temporaryURL)
        defer { try? fileHandle.close() }
        let errorHandle = try TemporaryItem.makeForOutput(errorURL)
        defer { try? errorHandle.close() }
        let reader = try FileHandle(forReadingFrom: temporaryURL)
        defer { try? reader.close() }
        executableURL = GitExecutableLocator.current(executableURL)
        let process = Process()
        process.executableURL = executableURL
        process.currentDirectoryURL = workspaceURL.standardizedFileURL
        process.arguments = arguments + paths.map { ":(top,exclude,literal)" + $0 }
        var settings = ["GIT_PAGER": "cat", "PAGER": "cat", "GIT_LITERAL_PATHSPECS": paths.isEmpty ? "1" : "0"]
        if let index { settings["GIT_INDEX_FILE"] = index.nativePath }
        process.environment = GitExecutableLocator.environment(for: executableURL, overrides: settings)
        let inputURL = temporaryURL.deletingPathExtension().appendingPathExtension("in")
        defer { if input != nil { TemporaryItem.remove(inputURL) } }
        var inputHandle: FileHandle?
        defer { try? inputHandle?.close() }
        if let input {
            try input.write(to: inputURL)
            inputHandle = try FileHandle(forReadingFrom: inputURL)
            process.standardInput = inputHandle
        } else {
            process.standardInput = FileHandle.childNullDevice()
        }
        process.standardOutput = fileHandle
        process.standardError = errorHandle
        let exit: ProcessExit
        do { exit = try ProcessExit(running: process) } catch {
            guard DiskLook.holdsFolder(workspaceURL) else { throw UnreachableFolder(folder: workspaceURL) }
            guard GitExecutableLocator.isMissing(executableURL) else { throw error }
            throw Self.withoutGit(in: workspaceURL)
        }

        var isCut = false
        do {
            while !exit.hasEnded {
                try Task.checkCancellation()
                let isLate = ContinuousClock.now >= deadline
                if isLate, !keepsPart {
                    terminate(process, exit)
                    throw GitDiffServiceError.timedOut
                }
                if try isLate || (stopsWhenFull && reader.seekToEnd() > outputLimit) {
                    terminate(process, exit)
                    isCut = true
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        } catch {
            terminate(process, exit)
            throw error
        }
        try fileHandle.synchronize()

        let size = try reader.seekToEnd(), isTruncated = size > outputLimit || isCut
        try reader.seek(toOffset: 0)
        var data = try reader.read(upToCount: Int(min(size, UInt64(outputLimit)))) ?? Data()
        if letters == .patch, isTruncated { data = data.lastIndex(of: 0x0A).map { data[...$0] } ?? Data() }
        let text = letters.text(data)
        let errorReader = try FileHandle(forReadingFrom: errorURL)
        defer { try? errorReader.close() }
        let errorText = String(decoding: try errorReader.read(upToCount: 64 * 1024) ?? Data(), as: UTF8.self)

        return Output(
            text: text,
            errorText: errorText,
            isTruncated: isTruncated,
            status: isCut ? 0 : exit.status
        )
    }

    static func withoutGit(in folder: URL) -> GitDiffServiceError {
        GitWorktreeOriginResolver.isInRepository(folder) ? .gitMissing : .notARepository
    }

    private func terminate(_ process: Process, _ exit: ProcessExit) {
        if !exit.hasEnded { NativeProcessTree.terminate(process: process) }
    }

}

struct GitLeftWork: Equatable, Sendable {
    var uncommittedFiles = 0
    var unpushedCommits = 0
    var openWorktrees = 0

    var isEmpty: Bool { uncommittedFiles == 0 && unpushedCommits == 0 && openWorktrees == 0 }
}

struct GitChangeSummary: Equatable, Sendable {
    var changedFiles = 0
    var additions = 0
    var deletions = 0
    var untrackedFiles = 0

    var fileCount: Int { changedFiles + untrackedFiles }
    var isEmpty: Bool { fileCount == 0 }

    init(changedFiles: Int = 0, additions: Int = 0, deletions: Int = 0, untrackedFiles: Int = 0) {
        self.changedFiles = changedFiles
        self.additions = additions
        self.deletions = deletions
        self.untrackedFiles = untrackedFiles
    }

    init(numstat: String) {
        var paths = Set<String>()
        for line in numstat.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            paths.insert(String(fields[2]))
            additions += Int(fields[0]) ?? 0
            deletions += Int(fields[1]) ?? 0
        }
        changedFiles = paths.count
    }
}

enum GitDiffTarget: Equatable, Sendable {
    case unstaged, staged
    case commit(String)
    case branch(base: String)
}

struct GitCommitSummary: Equatable, Identifiable, Sendable {
    let id: String
    let shortID: String
    let subject: String
    let date: Date
}

enum GitBaseBranch: Equatable, Sendable {
    case found(String)
    case missing
    case current
}

enum GitDiffServiceError: LocalizedError, Equatable, Sendable {
    case timedOut
    case changedSinceReview
    case notARepository
    case gitMissing
    case anotherOwner(allowing: String)
    case trackedAs(String, name: String)
    case tooManyNames
    case submoduleStays(String)
    case commandFailed(code: Int32, message: String)

    var errorDescription: String? {
        switch self {
        case .timedOut:
            return L10n.string("Diff loading timed out. Try Refresh again.")
        case .changedSinceReview:
            return L10n.string("Changes have changed. Refresh and review them again.")
        case .notARepository:
            return L10n.string("Changes need a Git repository")
        case .gitMissing:
            return HostWords.gitMissing
        case let .anotherOwner(command):
            return L10n.format("Git won’t open this repository because its folder belongs to another user. To allow it, run:\n%@",
                               command)
        case let .trackedAs(path, name):
            return L10n.format(
                "Nothing was discarded. “%@” may be the file Git tracks as “%@”. Rename it back, then refresh and try again.",
                path, name)
        case .tooManyNames:
            return L10n.string("Nothing was discarded. This repository has too many files to check first.")
        case let .submoduleStays(path):
            return L10n.format("Nothing was discarded. “%@” is a submodule at another commit; put it back with git submodule update.",
                               path)
        case let .commandFailed(code, message):
            let shown = HarnessAdapterError.shown(code)
            guard !message.isEmpty else { return L10n.format("Git failed (%@)", shown) }
            return GitFailureWords.of(message) ?? L10n.format("Git failed (%@): %@", shown, message)
        }
    }
}
