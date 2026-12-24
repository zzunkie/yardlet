import Foundation

@MainActor
final class NativeTerminalSession {
    let id = UUID()
    let workspaceURL: URL
    private(set) var hasEnded = false
    let hasShell = false
    let isRunning = false
    let isStarting = false
    let exitCode: Int32? = nil
    let terminationSignal: Int32? = nil
    let bufferText = ""
    var name: String?
    var number = 1
    var focusesWhenShown = false
    var onEnd: (() -> Void)?
    let isRunningProgram = false
    let isAtPrompt = false
    let foregroundIsUnknown = false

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
