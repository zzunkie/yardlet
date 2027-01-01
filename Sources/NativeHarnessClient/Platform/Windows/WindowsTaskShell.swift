import Foundation
import YardletRemote

@MainActor
final class TaskShellProcess: NativeSurfaceResource, TaskShell {
    static let size = TerminalGrid(columns: 120, rows: 30)
    static let scrollbackLines = 4_000
    private static let interrupt: UInt8 = 3

    let workingDirectory: URL
    let launch: ShellLaunchEnvironment
    var outputInterval: Duration = .milliseconds(100)
    var stopGracePeriod: Duration = .milliseconds(1_500)
    var readyTimeout: Duration = .seconds(30)
    var settlingPeriod: Duration = .milliseconds(80)
    var settlingLimit: Duration = .seconds(1)
    var isQuick: (URL) -> Bool = { DiskLook.isQuick($0) }
    var opening = ""

    private(set) var wasReset = false
    private let nonce: String
    private var marks: ShellOutputMarks
    private var console: WindowsPseudoConsole?
    private var output: TerminalOutputBuffer?
    private var screen = WindowsTerminalScreen(size: TaskShellProcess.size)
    private var commandFolder: URL?
    private(set) var hasStarted = false
    private var isReady = false
    private var hasExited = false
    private var isClosed = false
    private var lastDataAt = ContinuousClock.now
    private var current: TaskShellCommand?
    private var readyTask: Task<Void, Never>?

    init(workingDirectory: URL, launch: ShellLaunchEnvironment) {
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.launch = launch
        let nonce = UUID().uuidString.filter { $0 != "-" }.lowercased().prefix(16)
        self.nonce = String(nonce)
        marks = ShellOutputMarks(nonce: String(nonce))
    }

    var isAlive: Bool { !hasExited && !isClosed }
    var processID: Int32 { console?.processID ?? 0 }
    var isRunningCommand: Bool { current != nil }

    var hasOwnProcesses: Bool {
        guard isAlive, processID > 0 else { return false }
        return WindowsProcessAncestry.hasConsoleChild(processID)
    }

    func command(_ command: String, note: String?) -> any ShellCommandRunning {
        TaskShellCommand(text: command, note: note, shell: self)
    }

    fileprivate func begin(_ command: TaskShellCommand) {
        func refuse(_ reason: String) { command.report(ShellCommandResult(output: "", launchError: reason)) }
        guard current == nil else { return refuse(L10n.string("A shell command is already running")) }
        let place = workingDirectory
        guard !isQuick(place) else { return begin(command, folderExists: DiskLook.holdsFolder(place)) }
        current = command
        Task { @MainActor [weak self] in
            let exists = await DiskLook.wait(at: place) { DiskLook.holdsFolder(place) }
            guard let self, self.current === command else { return }
            self.begin(command, folderExists: exists)
        }
    }

    private func begin(_ command: TaskShellCommand, folderExists: Bool) {
        guard command.phase == .waiting else { return }
        let folder = ExecutableLookup.current.nativePath(workingDirectory)
        func refuse(_ reason: String) {
            current = nil
            command.report(ShellCommandResult(output: "", launchError: reason))
        }
        guard folderExists else {
            refuse(L10n.format("Working directory “%@” does not exist", folder))
            return close()
        }
        guard isAlive else { return refuse(L10n.string("The shell exited before it was ready")) }
        current = command
        command.hasFolder = true
        if !hasStarted {
            start(in: folder)
        } else if isReady {
            type(command)
        }
    }

    private func start(in folder: String) {
        hasStarted = true
        let commandFolder = FileManager.default.temporaryDirectory.appending(path: "yardlet-shell-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: commandFolder, withIntermediateDirectories: true)
        } catch {
            return failStart(error.localizedDescription)
        }
        self.commandFolder = commandFolder
        showNewScreen()
        NativeSurfaceResourceRegistry.shared.register(self)
        let program = launch.executable, environment = launch.windowsEnvironment(), size = Self.size, place = workingDirectory
        let arguments = launch.arguments + ["-NoExit", "-Command", setup(in: folder, commandFolder)]
        let open: @Sendable () -> Result<WindowsPseudoConsole, any Error> = {
            Result {
                try WindowsPseudoConsole(program: program, arguments: arguments, environment: environment, folder: folder, size: size)
            }
        }
        guard !isQuick(place) else { return use(open()) }
        Task { @MainActor [weak self] in
            let opened = await DiskLook.wait(at: place, open)
            guard let self, self.isAlive else {
                if case let .success(console) = opened { console.discard() }
                return
            }
            self.use(opened)
        }
    }

    private func use(_ opened: Result<WindowsPseudoConsole, any Error>) {
        switch opened {
        case let .success(console): follow(console)
        case let .failure(error): failStart(error.localizedDescription)
        }
    }

    private func follow(_ console: WindowsPseudoConsole) {
        let output = TerminalOutputBuffer()
        self.console = console
        self.output = output
        console.follow { [weak self] bytes in
            guard output.append(bytes) else { return }
            Task { @MainActor in self?.take(output) }
        } exit: { [weak self] code in
            Task { @MainActor in await self?.shellEnded(output, code: code) }
        }
        let timeout = readyTimeout
        readyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, !Task.isCancelled, !self.isReady, self.isAlive else { return }
            self.failStart(L10n.format("The shell did not become ready within %lld seconds",
                                       Int64(timeout.components.seconds)))
        }
    }

    private func setup(in folder: String, _ commandFolder: URL) -> String {
        let file = ExecutableLookup.current.nativePath(commandFolder.appending(path: "command"))
        let chains = L10n.string("Windows PowerShell 5.1 doesn't know && and ||. Use ; instead, or install PowerShell 7.")
        return """
        \(opening)
        Remove-Module PSReadLine -ErrorAction Ignore
        if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
        function global:__yardlet {
        Write-Host "$([char]27)[H$([char]27)[2J\(mark("S"))" -NoNewline
        { Invoke-Expression (Get-Content -Raw -Encoding UTF8 -LiteralPath \(PowerShellText.literal(file))) } }
        } else {
        function global:__yardlet {
        [Console]::Clear()
        [Console]::Write("\(mark("S"))")
        try { [scriptblock]::Create([IO.File]::ReadAllText(\(PowerShellText.literal(file)))) }
        catch { $e = $_.Exception; if ($e.InnerException) { $e = $e.InnerException }; Write-Host $e.Message -ForegroundColor Red
        if ($PSVersionTable.PSVersion.Major -lt 6 -and ($e.Errors | Where-Object { $_.ErrorId -eq 'InvalidEndOfLine' })) {
        Write-Host \(PowerShellText.literal(chains)) }
        {} } } }
        function global:__yardletPrompt {
        $ok = $?
        $code = if ($ok) { 0 } elseif ($global:LASTEXITCODE) { $global:LASTEXITCODE } else { 1 }
        "\(mark("P", status: "$code"))" }
        function global:__yardletReset { ${function:global:prompt} = ${function:__yardletPrompt} }
        __yardletReset
        Set-Location -LiteralPath \(PowerShellText.literal(folder))
        """
    }

    private func mark(_ kind: String, status: String? = nil) -> String {
        "$([char]27)]6973;\(kind);\(nonce)\(status.map { ";" + $0 } ?? "")$([char]7)"
    }

    private func type(_ command: TaskShellCommand) {
        guard let commandFolder else { return failStart(L10n.string("The shell exited before it was ready")) }
        do {
            try FileManager.default.createDirectory(at: commandFolder, withIntermediateDirectories: true)
            try KeptFile.replace(commandFolder.appending(path: "command"), with: Data(command.text.utf8))
        } catch {
            current = nil
            return command.report(ShellCommandResult(output: "", launchError: error.localizedDescription))
        }
        command.phase = .typed
        console?.write(Array(". (__yardlet); __yardletReset\r".utf8))
    }

    private func showNewScreen() {
        screen = WindowsTerminalScreen(size: Self.size, scrollback: Self.scrollbackLines)
        screen.onAnswer = { [weak self] in self?.console?.write(Array($0)) }
    }

    private func take(_ output: TerminalOutputBuffer) {
        guard output === self.output else { return }
        let next = output.take(atMost: 65_536)
        read(next.bytes)
        if next.hasMore { Task { self.take(output) } }
    }

    private func read(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        lastDataAt = .now
        for event in marks.feed(bytes[...]) {
            switch event {
            case let .output(bytes):
                screen.terminal.feed(byteArray: bytes)
                showOutput()
            case .mark("S", _):
                guard let current, current.phase == .typed else { continue }
                current.phase = .capturing
                showNewScreen()
            case let .mark("P", status):
                if !isReady {
                    isReady = true
                    readyTask?.cancel()
                    if let current, current.phase == .waiting, current.hasFolder { type(current) }
                } else if let current, current.phase == .capturing || current.phase == .typed {
                    settle(current, exitCode: status)
                }
            case .mark:
                continue
            }
        }
    }

    private func settle(_ command: TaskShellCommand, exitCode: Int32?) {
        command.phase = .settling
        Task { @MainActor [weak self] in
            await self?.waitForLastOutput()
            self?.finish(command, exitCode: exitCode)
        }
    }

    private func waitForLastOutput() async {
        let markedAt = ContinuousClock.now
        while ContinuousClock.now - max(markedAt, lastDataAt) < settlingPeriod, ContinuousClock.now - markedAt < settlingLimit {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func showOutput() {
        guard let command = current, command.phase == .capturing, command.outputTask == nil, command.onOutput != nil else { return }
        let interval = max(outputInterval, command.readingTime * 10)
        command.outputTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: interval)
            guard let self, !Task.isCancelled, self.current === command else { return }
            command.outputTask = nil
            command.readingTime = ContinuousClock().measure {
                command.onOutput?(command.withNote(self.screen.terminal.commandText()))
            }
        }
    }

    fileprivate func stop(_ command: TaskShellCommand) {
        guard current === command, !command.stopRequested else { return }
        command.stopRequested = true
        guard command.phase != .waiting else { return finish(command, exitCode: nil) }
        console?.write([Self.interrupt])
        let grace = stopGracePeriod
        command.stopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, !Task.isCancelled, self.current === command, command.phase != .settling else { return }
            self.wasReset = true
            self.finish(command, exitCode: nil)
            self.endShell()
        }
    }

    private func finish(_ command: TaskShellCommand, exitCode: Int32?) {
        guard current === command else { return }
        current = nil
        let text = command.phase == .waiting ? "" : screen.terminal.commandText(markingTruncation: true)
        var result = ShellCommandResult(output: command.withNote(ClaudeBashMessage.capped(text)), exitCode: exitCode)
        result.wasStopped = command.stopRequested
        command.report(result)
    }

    private func shellEnded(_ output: TerminalOutputBuffer, code: Int32) async {
        guard output === self.output else { return }
        hasExited = true
        read(output.take(atMost: .max).bytes)
        defer { endShell() }
        guard let command = current else { return }
        guard isReady else { return failStart(L10n.string("The shell exited before it was ready")) }
        finish(command, exitCode: code)
    }

    private func failStart(_ reason: String) {
        let command = current
        current = nil
        endShell()
        command?.report(ShellCommandResult(output: "", launchError: reason))
    }

    private func endShell() {
        hasExited = true
        readyTask?.cancel()
        output?.close()
        output = nil
        console?.stop()
        console = nil
        if let commandFolder { TemporaryItem.remove(commandFolder) }
        commandFolder = nil
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        let command = current
        current = nil
        command?.discard()
        endShell()
    }

    func stop() { close() }

    func terminateForApplicationShutdown() { close() }
}

@MainActor
final class TaskShellCommand: ShellCommandRunning {
    enum Phase {
        case waiting
        case typed
        case capturing
        case settling
    }

    let text: String
    let note: String?
    var onOutput: ((String) -> Void)?
    var onFinish: ((ShellCommandResult) -> Void)?
    private weak var shell: TaskShellProcess?

    fileprivate var phase = Phase.waiting
    fileprivate var hasFolder = false
    fileprivate var stopRequested = false
    fileprivate var readingTime: Duration = .zero
    fileprivate var outputTask: Task<Void, Never>?
    fileprivate var stopTask: Task<Void, Never>?
    private var finished = false

    fileprivate init(text: String, note: String?, shell: TaskShellProcess) {
        self.text = text
        self.note = note
        self.shell = shell
    }

    func start() {
        guard let shell else {
            return report(ShellCommandResult(output: "", launchError: L10n.string("The shell exited before it was ready")))
        }
        shell.begin(self)
    }

    func stop() {
        shell?.stop(self)
    }

    func terminate() {
        shell?.close()
    }

    fileprivate func report(_ result: ShellCommandResult) {
        guard !finished else { return }
        let onFinish = onFinish
        discard()
        onFinish?(result)
    }

    fileprivate func discard() {
        outputTask?.cancel()
        stopTask?.cancel()
        finished = true
        onFinish = nil
        onOutput = nil
    }

    fileprivate func withNote(_ output: String) -> String {
        guard let note else { return output }
        return output.isEmpty ? note : note + "\n" + output
    }
}
