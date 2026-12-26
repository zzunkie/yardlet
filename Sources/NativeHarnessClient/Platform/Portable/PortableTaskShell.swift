import Foundation

@MainActor
final class TaskShellProcess: TaskShell {
    let workingDirectory: URL
    let isAlive = false
    let wasReset = false
    let hasOwnProcesses = false
    let isRunningCommand = false

    init(workingDirectory: URL, launch: ShellLaunchEnvironment) {
        self.workingDirectory = workingDirectory
    }

    func command(_ command: String, note: String?) -> any ShellCommandRunning {
        UnavailableShellCommand()
    }

    func close() {}
}

final class UnavailableShellCommand: ShellCommandRunning {
    var onOutput: ((String) -> Void)?
    var onFinish: ((ShellCommandResult) -> Void)?

    func start() { onFinish?(ShellCommandResult(output: "", exitCode: nil, launchError: "No shell runs on this platform.")) }
    func stop() {}
    func terminate() {}
}
