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
final class NativeTerminalSession {
    let id = UUID()
    let workspaceURL: URL
    private(set) var hasEnded = false
    let hasShell = false
    let isRunning = false
    let exitCode: Int32? = nil
    let terminationSignal: Int32? = nil
    let bufferText = ""
    var name: String?
    var number = 1
    var focusesWhenShown = false
    var onEnd: (() -> Void)?
    let isRunningProgram = false
    let isAtPrompt = false

    init(workspaceURL: URL, launch: ShellLaunchEnvironment = .userLoginShell(), taskID: UUID? = nil) {
        self.workspaceURL = workspaceURL
    }

    func move(toTask id: UUID) {}
    func disableClipboardAccess() {}
    func start() {}

    func end() {
        guard !hasEnded else { return }
        hasEnded = true
        let onEnd = onEnd
        self.onEnd = nil
        onEnd?()
    }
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
