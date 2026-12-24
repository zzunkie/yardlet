import Foundation
import Observation

@MainActor
@Observable
final class NativeTerminalSession: NativeSurfaceResource {
    let id = UUID()
    let workspaceURL: URL
    let launch: ShellLaunchEnvironment
    let terminationSignal: Int32? = nil
    let foregroundIsUnknown = false
    var name: String?
    var number = 1
    var dismissedFolderNotice: URL?
    private(set) var isRunning = false
    private(set) var hasEnded = false
    private(set) var exitCode: Int32?
    private(set) var actionError: String?
    private(set) var generation = 0
    @ObservationIgnored var focusesWhenShown = false
    @ObservationIgnored var onEnd: (() -> Void)?
    @ObservationIgnored var onScreenChange: (() -> Void)?
    @ObservationIgnored var onCopy: ((String) -> Void)?
    @ObservationIgnored private(set) var allowsClipboard = true
    @ObservationIgnored private(set) var screen: WindowsTerminalScreen
    @ObservationIgnored private(set) var size = WindowsPseudoConsole.Size(columns: 80, rows: 24)
    @ObservationIgnored private var taskID: UUID?
    @ObservationIgnored private var console: WindowsPseudoConsole?
    @ObservationIgnored private var output: TerminalOutputBuffer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastOutputAt: ContinuousClock.Instant?
    @ObservationIgnored private var registeredShell: Int32?

    init(workspaceURL: URL, launch: ShellLaunchEnvironment = .userLoginShell(), taskID: UUID? = nil) {
        self.workspaceURL = workspaceURL
        self.launch = launch
        self.taskID = taskID
        screen = WindowsTerminalScreen(size: size)
        NativeSurfaceResourceRegistry.shared.register(self)
    }

    var hasShell: Bool { started }

    var bufferText: String { screen.terminal.unwrappedText }

    var statusText: String {
        if isRunning { return L10n.string("Running") }
        if let exitCode { return L10n.format("Exited (%d)", exitCode) }
        return L10n.string("Stopped")
    }

    var isRunningProgram: Bool {
        guard isRunning, let console else { return false }
        return WindowsProcessAncestry.hasConsoleChild(console.processID)
    }

    var isAtPrompt: Bool {
        isRunning && screen.terminal.getCursorLocation().x > 0 && !isRunningProgram
    }

    func move(toTask id: UUID) {
        guard taskID != id else { return }
        unregisterShell()
        taskID = id
        registerShell()
    }

    func disableClipboardAccess() { allowsClipboard = false }

    func start() {
        guard !started, !hasEnded else { return }
        started = true
        exitCode = nil
        actionError = nil
        lastOutputAt = nil
        screen = WindowsTerminalScreen(size: size)
        screen.onAnswer = { [weak self] in self?.console?.write(Array($0)) }
        screen.onCopy = { [weak self] in
            if self?.allowsClipboard == true { self?.onCopy?($0) }
        }
        do {
            let console = try WindowsPseudoConsole(program: launch.executable, arguments: launch.arguments,
                                                   environment: launch.windowsEnvironment(),
                                                   folder: ExecutableLookup.current.nativePath(workspaceURL), size: size)
            let output = TerminalOutputBuffer()
            self.console = console
            self.output = output
            isRunning = true
            registerShell()
            console.follow { [weak self] bytes in
                guard output.append(bytes) else { return }
                Task { @MainActor in self?.show(output) }
            } exit: { [weak self] code in
                Task { @MainActor in self?.shellEnded(output, code: code) }
            }
        } catch {
            actionError = error.localizedDescription
        }
        onScreenChange?()
    }

    func send(_ bytes: [UInt8]) {
        guard isRunning, !bytes.isEmpty else { return }
        actionError = nil
        console?.write(bytes)
    }

    func send(_ text: String) { send(Array(text.utf8)) }

    func resize(columns: Int, rows: Int) {
        let next = WindowsPseudoConsole.Size(columns: max(2, min(columns, 500)), rows: max(2, min(rows, 300)))
        guard next != size else { return }
        size = next
        console?.resize(next)
        screen.terminal.resize(cols: next.columns, rows: next.rows)
        onScreenChange?()
    }

    func runWhenReady(_ command: String) async -> Bool {
        guard await waitUntilReady() else {
            actionError = L10n.string("The command was not sent because the shell prompt could not be confirmed.")
            return false
        }
        let isBracketed = screen.terminal.bracketedPasteMode
        guard let text = isBracketed ? command : Self.typed(command, in: launch.executable) else {
            actionError = L10n.string(
                "The command was not sent because it has characters this shell would take for keys, such as tabs.")
            return false
        }
        actionError = nil
        send(Self.pasted(text, bracketed: isBracketed) + "\r")
        return true
    }

    static func typed(_ command: String, in shell: String?) -> String? {
        guard command.unicodeScalars.contains(where: PowerShellText.isKey) else { return command }
        let name = shell.map { ExecutableLookup.current.programName(of: $0).lowercased() }
        return name == "pwsh" || name == "powershell" ? "Invoke-Expression " + PowerShellText.typed(command) : nil
    }

    static func pasted(_ text: String, bracketed: Bool) -> String {
        let lines = text.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        guard bracketed, lines.unicodeScalars.contains(where: { $0 == "\r" || PowerShellText.isKey($0) }) else { return lines }
        return "\u{1B}[200~" + lines + "\u{1B}[201~"
    }

    func restart() {
        stop()
        generation += 1
        start()
    }

    func stop() {
        unregisterShell()
        output?.close()
        output = nil
        console?.stop()
        console = nil
        started = false
        isRunning = false
    }

    func terminateForApplicationShutdown() { stop() }

    func end() {
        guard !hasEnded else { return }
        hasEnded = true
        stop()
        let onEnd = onEnd
        self.onEnd = nil
        onEnd?()
    }

    private func show(_ output: TerminalOutputBuffer) {
        guard output === self.output else { return }
        let next = output.take(atMost: 65_536)
        feed(next.bytes)
        if next.hasMore { Task { self.show(output) } }
    }

    private func feed(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        lastOutputAt = .now
        screen.terminal.feed(byteArray: bytes)
        onScreenChange?()
    }

    private func shellEnded(_ output: TerminalOutputBuffer, code: Int32) {
        guard output === self.output else { return }
        feed(output.take(atMost: .max).bytes)
        exitCode = code
        isRunning = false
        unregisterShell()
        onScreenChange?()
    }

    private func waitUntilReady(quietPeriod: Duration = .milliseconds(300), limit: Duration = .seconds(10)) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if let lastOutputAt, ContinuousClock.now - lastOutputAt >= quietPeriod, isAtPrompt { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func registerShell() {
        unregisterShell()
        guard isRunning, let taskID, let console else { return }
        TaskProcessRegistry.shared.register(console.processID, owner: .task(taskID))
        registeredShell = console.processID
    }

    private func unregisterShell() {
        guard let taskID, let registeredShell else { return }
        TaskProcessRegistry.shared.unregister(registeredShell, owner: .task(taskID))
        self.registeredShell = nil
    }
}
