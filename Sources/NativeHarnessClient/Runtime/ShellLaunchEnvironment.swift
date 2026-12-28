import Foundation

struct ShellLaunchEnvironment: Equatable, Sendable {
    var executable: String
    var arguments: [String]
    var overrides: [String: String] = [:]
    var isWhole = false

    static let terminalVariables: [String: String] = [
        "TERM": "xterm-256color",
        "COLORTERM": "truecolor",
        "PAGER": "cat",
        "GIT_PAGER": "cat"
    ]

    struct Start: Equatable, Sendable {
        let executable: String
        let arguments: [String]
        let environment: [String]
        let processName: String
        let currentDirectory: String
    }

    func environment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        adding runnerVariables: [String: String] = [:]
    ) -> [String: String] {
        base.merging(Self.terminalVariables) { $1 }
            .merging(runnerVariables) { $1 }
            .merging(overrides) { $1 }
    }

    func start(
        in folder: URL,
        base: [String: String] = ProcessInfo.processInfo.environment,
        adding runnerVariables: [String: String] = [:]
    ) -> Start {
        Start(
            executable: executable,
            arguments: arguments,
            environment: environment(base: base, adding: runnerVariables).map { "\($0.key)=\($0.value)" }.sorted(),
            processName: URL(filePath: executable).lastPathComponent,
            currentDirectory: Self.directoryPath(folder)
        )
    }

    static func directoryPath(_ url: URL) -> String {
        PathRules.current.withoutTrailingSlash(url.standardizedFileURL.path(percentEncoded: false))
    }
}
