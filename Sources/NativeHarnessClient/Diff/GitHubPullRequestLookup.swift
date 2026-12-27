import Foundation

struct GitHubCLIOutput: Equatable, Sendable {
    let status: Int32
    let output: Data
    let errorText: String
}

enum GitHubCLIFailure: Error, Equatable, Sendable {
    case missing
    case timedOut
    case couldNotStart
}

protocol GitHubCLIRunning: Sendable {
    func run(_ arguments: [String], in directory: URL, timeout: Duration) async throws -> GitHubCLIOutput
}

struct LocalGitHubCLI: GitHubCLIRunning {
    static let standardPaths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh"]
    static let windowsInstallPaths = [
        ("ProgramFiles", "GitHub CLI\\gh.exe"),
        ("ProgramFiles(x86)", "GitHub CLI\\gh.exe"),
        ("USERPROFILE", "scoop\\apps\\gh\\current\\bin\\gh.exe")
    ]

    static let environment = [
        "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
        "GH_SPINNER_DISABLED": "1", "GH_PAGER": "cat", "PAGER": "cat", "NO_COLOR": "1", "CLICOLOR": "0"
    ].merging(GitExecutableLocator.quietVariables) { $1 }

    private static let leftoverTime: Duration = .seconds(1)

    private let find: @Sendable () -> URL?

    init() {
        find = { LocalGitHubCLI.locate() }
    }

    init(executableURL: URL?) {
        find = { executableURL }
    }

    static func locate(
        candidates: [String] = defaultCandidates(),
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutableFile: (String) -> Bool = isProgram
    ) -> URL? {
        #if os(Windows)
        let paths = candidates
        #else
        let paths = candidates + [homeURL.appending(path: ".local/bin/gh").path(percentEncoded: false)]
        #endif
        return paths.first(where: isExecutableFile).map { URL(filePath: $0) }
    }

    static func defaultCandidates() -> [String] {
        #if os(Windows)
        return GitExecutableLocator.windowsCandidates(named: "gh.exe", installPaths: windowsInstallPaths,
                                                      environment: RuntimeProcessEnvironment.app)
        #else
        return standardPaths
        #endif
    }

    static func isProgram(_ path: String) -> Bool {
        #if os(Windows)
        return GitExecutableLocator.isExecutableFile(path)
        #else
        return FileManager.default.isExecutableFile(atPath: path)
        #endif
    }

    static func startFolder(for directory: URL) -> URL {
        TaskFolderMissing(workspaceURL: directory) == nil ? directory : FileManager.default.homeDirectoryForCurrentUser
    }

    func run(_ arguments: [String], in directory: URL, timeout: Duration) async throws -> GitHubCLIOutput {
        guard let executableURL = find() else { throw GitHubCLIFailure.missing }
        return try await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe.childOutput()
            let error = Pipe.childOutput()
            process.executableURL = executableURL
            process.arguments = arguments
            process.currentDirectoryURL = Self.startFolder(for: directory)
            process.environment = RuntimeProcessEnvironment.values(executableURL: executableURL,
                                                                    overrides: Self.environment)
            process.standardInput = FileHandle.childNullDevice()
            process.standardOutput = output
            process.standardError = error
            let exit: ProcessExit
            do {
                exit = try ProcessExit(running: process)
            } catch {
                throw GitHubCLIFailure.couldNotStart
            }
            let standardOutput = PipeOutput(reading: output.fileHandleForReading)
            let standardError = PipeOutput(reading: error.fileHandleForReading)
            guard await exit.wait(timeout: timeout) else {
                NativeProcessTree.terminate(process: process)
                standardOutput.stop()
                standardError.stop()
                throw GitHubCLIFailure.timedOut
            }
            let data = await standardOutput.finish(within: Self.leftoverTime)
            let errorData = await standardError.finish(within: Self.leftoverTime)
            return GitHubCLIOutput(status: exit.status, output: data,
                                   errorText: String(decoding: errorData.prefix(16 * 1024), as: UTF8.self))
        }.value
    }
}

struct GitHubPullRequestClient: Sendable {
    enum Answer: Equatable, Sendable {
        case found(TaskPullRequest)
        case none
        case unavailable
    }

    let cli: any GitHubCLIRunning
    var timeout: Duration = .seconds(20)

    func pullRequest(at url: URL, in folder: URL) async -> Answer {
        await view([url.absoluteString], in: folder, source: .transcriptLink)
    }

    func pullRequest(forBranch branch: String, in folder: URL) async -> Answer {
        await view([], in: folder, source: .branch(branch))
    }

    private func view(_ selector: [String], in folder: URL, source: TaskPullRequest.Source) async -> Answer {
        let output: GitHubCLIOutput
        do {
            output = try await cli.run(["pr", "view"] + selector + ["--json", GitHubPullRequestStatus.fields],
                                       in: folder, timeout: timeout)
        } catch {
            return .unavailable
        }
        guard output.status == 0 else {
            if case .branch = source, output.errorText.lowercased().contains("no pull requests found") {
                return .none
            }
            return .unavailable
        }
        return GitHubPullRequestStatus.parse(output.output, source: source).map(Answer.found) ?? .unavailable
    }
}

struct TaskPullRequestRefreshPolicy: Equatable, Sendable {
    enum Occasion: Equatable, Sendable {
        case shown
        case stillShown
    }

    var refreshInterval: TimeInterval = 180
    var rowRefreshInterval: TimeInterval = 300
    var minimumInterval: TimeInterval = 60
    var maximumConcurrentQueries = 2

    func shouldAsk(lastAsked: Date?, now: Date, occasion: Occasion, isFocused: Bool = true,
                   subjectChanged: Bool, settled: Bool) -> Bool {
        if subjectChanged { return true }
        guard let lastAsked else { return true }
        if settled { return false }
        let elapsed = now.timeIntervalSince(lastAsked)
        if occasion == .shown { return elapsed >= minimumInterval }
        return elapsed >= (isFocused ? refreshInterval : rowRefreshInterval)
    }
}

struct TaskPullRequestTarget: Equatable, Sendable {
    let taskID: UUID
    let workspaceURL: URL
    let claudeConversation: ClaudeConversationReference?
    let isWorking: Bool

    init(taskID: UUID, workspaceURL: URL, claudeConversation: ClaudeConversationReference?, isWorking: Bool) {
        self.taskID = taskID
        self.workspaceURL = workspaceURL
        self.claudeConversation = claudeConversation
        self.isWorking = isWorking
    }

    init(session: SessionRecord, environment: [String: String] = TaskPullRequestTarget.environment) {
        let conversation: ClaudeConversationReference? = session.harness == .claudeCode
            ? session.providerSessionID.flatMap { id in
                id.isEmpty ? nil : ClaudeConversationReference(
                    taskID: session.id, providerSessionID: id,
                    configDirectory: ClaudeSubagentTranscriptReader.configDirectory(
                        connection: session.connection, environment: environment, workspaceURL: session.workspaceURL))
            }
            : nil
        self.init(taskID: session.id, workspaceURL: session.workspaceURL, claudeConversation: conversation,
                  isWorking: session.status == .running || session.status == .waitingForApproval)
    }

    static let environment = ProcessInfo.processInfo.environment
}

struct TaskPullRequestSources: Sendable {
    var scanLink: @Sendable (ClaudeConversationReference, ClaudePullRequestLinkScan?) -> ClaudePullRequestLinkScan?
    var gitHubBranch: @Sendable (URL) -> String?
    var gitHub: GitHubPullRequestClient
    var appLinks: @Sendable (ClaudeConversationReference) -> [TaskPullRequestLink] = { _ in [] }

    static func live(
        scanLink: @escaping @Sendable (ClaudeConversationReference, ClaudePullRequestLinkScan?) -> ClaudePullRequestLinkScan?,
        appLinks: @escaping @Sendable (ClaudeConversationReference) -> [TaskPullRequestLink]
    ) -> TaskPullRequestSources {
        TaskPullRequestSources(scanLink: scanLink, gitHubBranch: { branchToAsk(in: $0) },
                               gitHub: GitHubPullRequestClient(cli: LocalGitHubCLI()), appLinks: appLinks)
    }

    static func branchToAsk(in folder: URL, reader: GitMetadataReader = .live) -> String? {
        guard GitWorktreeOriginResolver.hasGitHubRemote(folder, reader: reader),
              let branch = GitWorktreeOriginResolver.currentBranch(folder, reader: reader),
              !GitWorktreeOriginResolver.defaultBranches(folder, reader: reader).contains(branch) else { return nil }
        return branch
    }
}
