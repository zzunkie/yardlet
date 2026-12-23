import Foundation

@MainActor
final class AccountLoginController {
    private(set) var isRunning = false
    var phase: AccountConnectionPhase { .cancelled }

    var connectionVerified: Bool { false }
    var onSuccessfulCompletion: (() -> Void)?
    func start(_ command: AccountInteractiveCommand, verifySuccessfulExit: (() async -> Bool)? = nil) {}
    func stop() {}
    func completeVerifiedConnection() {}
}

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

@MainActor
final class BrowserPreviewModel {
    private(set) var address = ""
    private(set) var title = ""
    private(set) var isLoading = false
    var onChange: (() -> Void)?

    init(preferences: BrowserPreviewPreferences = .init()) {
        address = preferences.address
    }

    func navigate() {}

    func terminateForApplicationShutdown() {}
}

@MainActor
final class ConversationRenderState {
    init() {}
}

final class UnavailableShellCommand: ShellCommandRunning {
    var onOutput: ((String) -> Void)?
    var onFinish: ((ShellCommandResult) -> Void)?

    func start() { onFinish?(ShellCommandResult(output: "", exitCode: nil, launchError: "No shell runs on this platform.")) }
    func stop() {}
    func terminate() {}
}
