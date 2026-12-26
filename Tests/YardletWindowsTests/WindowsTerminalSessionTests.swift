import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsTerminalSessionTests: XCTestCase {
    func testAProgramWritesToTheConsoleAndReportsItsExitCode() async throws {
        let console = try WindowsPseudoConsole(program: Self.commandPrompt, arguments: ["/d", "/c", "echo 한글 words&exit 7"],
                                               environment: ProcessInfo.processInfo.environment,
                                               folder: ExecutableLookup.current.nativePath(FileManager.default.temporaryDirectory),
                                               size: TerminalGrid(columns: 60, rows: 10))
        let seen = SeenOutput()
        let code = await withCheckedContinuation { done in
            console.follow { seen.add($0) } exit: { done.resume(returning: $0) }
        }
        XCTAssertEqual(code, 7)
        XCTAssertTrue(seen.text.contains("한글 words"), seen.text)
    }

    func testAMissingProgramSaysWhy() {
        XCTAssertThrowsError(try WindowsPseudoConsole(program: #"C:\nothing\here.exe"#, arguments: [], environment: [:],
                                                      folder: #"C:\"#, size: TerminalGrid(columns: 80, rows: 24))) { error in
            XCTAssertEqual((error as? WindowsPseudoConsole.Failure)?.errorDescription, L10n.format("“%@” doesn't exist.", "here.exe"))
        }
        XCTAssertNil(WindowsErrorWords.of(DWORD(ERROR_BAD_EXE_FORMAT)), "Its words have a gap for the program's name")
        XCTAssertNil(WindowsErrorWords.of(0x2FFF_FFFF))
    }

    @MainActor
    func testATerminalThatCannotStartKeepsTheReasonUntilItStarts() {
        let missing = Self.session(launch: ShellLaunchEnvironment(executable: #"C:\nothing\here.exe"#, arguments: []))
        missing.start()
        XCTAssertFalse(missing.isRunning)
        XCTAssertEqual(missing.startFailure, L10n.format("“%@” doesn't exist.", "here.exe"))
        XCTAssertEqual(missing.actionError, missing.startFailure)
        missing.end()

        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-gone-\(Foundation.UUID().uuidString)")
        let homeless = NativeTerminalSession(workspaceURL: folder,
                                             launch: ShellLaunchEnvironment(executable: Self.commandPrompt, arguments: ["/d"]))
        homeless.start()
        XCTAssertEqual(homeless.startFailure, UnreachableFolder(folder: folder).localizedDescription)
        homeless.end()
    }

    @MainActor
    func testACommandRunsAtThePromptAndAProgramCountsAsRunning() async throws {
        let session = Self.session(launch: ShellLaunchEnvironment(executable: Self.commandPrompt, arguments: ["/d", "/k", "prompt $P$G"]))
        XCTAssertFalse(session.hasShell)
        session.start()
        XCTAssertNil(session.actionError)
        session.resize(columns: 100, rows: 30)

        let ran = await session.runWhenReady("echo sum-%NUMBER_OF_PROCESSORS%-end")
        XCTAssertTrue(ran, session.bufferText)
        let expected = "sum-\(ProcessInfo.processInfo.environment["NUMBER_OF_PROCESSORS"] ?? "")-end"
        await Self.wait { session.bufferText.contains(expected) }
        XCTAssertTrue(session.bufferText.contains(expected), session.bufferText)
        XCTAssertFalse(session.isRunningProgram)

        session.send("ping -n 30 127.0.0.1 >nul\r")
        await Self.wait { session.isRunningProgram }
        XCTAssertTrue(session.isRunningProgram)
        XCTAssertFalse(session.isAtPrompt)

        var ended = false
        session.onEnd = { ended = true }
        session.end()
        XCTAssertTrue(ended)
        XCTAssertFalse(session.isRunning)
    }

    @MainActor
    func testTheShellsOwnExitShowsItsCodeAndARestartStartsAgain() async throws {
        let session = Self.session(launch: ShellLaunchEnvironment(executable: Self.commandPrompt, arguments: ["/d", "/k", "prompt $P$G"]))
        session.start()
        _ = await session.runWhenReady("exit 3")
        await Self.wait { !session.isRunning }
        XCTAssertEqual(session.exitCode, 3)
        XCTAssertTrue(session.hasShell)

        session.restart()
        XCTAssertTrue(session.isRunning)
        XCTAssertNil(session.exitCode)
        session.end()
    }

    @MainActor
    func testAShellOnASlowDriveGetsWhatWasTypedWhileItStarted() async throws {
        let session = Self.session(launch: ShellLaunchEnvironment(executable: Self.commandPrompt, arguments: ["/d", "/k", "prompt $P$G"]),
                                   isQuick: false)
        session.start()
        XCTAssertTrue(session.isStarting)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.statusText, L10n.string("Starting…"))
        session.send("echo early-%NUMBER_OF_PROCESSORS%-word\r")
        let expected = "early-\(ProcessInfo.processInfo.environment["NUMBER_OF_PROCESSORS"] ?? "")-word"
        await Self.wait { session.bufferText.contains(expected) }
        XCTAssertTrue(session.bufferText.contains(expected), session.bufferText)
        XCTAssertFalse(session.isStarting)
        session.end()
    }

    @MainActor
    func testAShellClosedWhileItStartsStaysClosed() async throws {
        let session = Self.session(launch: ShellLaunchEnvironment(executable: Self.commandPrompt, arguments: ["/d", "/k", "prompt $P$G"]),
                                   isQuick: false)
        session.start()
        session.end()
        XCTAssertFalse(session.isStarting)
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.bufferText.trimmingCharacters(in: .whitespacesAndNewlines), "")
    }

    @MainActor
    func testTheDefaultShellReachesItsPrompt() async throws {
        var launch = ShellLaunchEnvironment.userLoginShell()
        XCTAssertTrue(launch.executable.lowercased().hasSuffix("pwsh.exe") || launch.executable.lowercased().hasSuffix("powershell.exe"))
        launch.arguments.append("-NoProfile")
        let session = Self.session(launch: launch)
        session.start()
        let ran = await session.runWhenReady("\"$($env:TERM)|$($env:GIT_PAGER)|$(6 * 7)\"")
        XCTAssertTrue(ran, session.bufferText)
        await Self.wait { session.bufferText.contains("xterm-256color|cat|42") }
        XCTAssertTrue(session.bufferText.contains("xterm-256color|cat|42"), session.bufferText)
        session.end()
    }

    func testOutputWaitsWhileNobodyTakesItAndStopsWhenClosed() async {
        let output = TerminalOutputBuffer(limit: 4)
        XCTAssertTrue(output.append([1, 2]))
        XCTAssertFalse(output.append([3, 4, 5]))
        let blocked = Task.detached { output.append([6]) }
        try? await Task.sleep(for: .milliseconds(50))
        let first = output.take(atMost: 3)
        XCTAssertEqual(first.bytes, [1, 2, 3])
        XCTAssertTrue(first.hasMore)
        _ = await blocked.value
        XCTAssertEqual(output.take(atMost: 10).bytes, [4, 5, 6])
        XCTAssertTrue(output.append([7]))
        output.close()
        XCTAssertFalse(output.append([8]))
        XCTAssertEqual(output.take(atMost: 10).bytes, [])
    }

    @MainActor
    func testPastedLinesEndTheWayAConsoleExpects() {
        XCTAssertEqual(NativeTerminalSession.pasted("dir\n", bracketed: true), "dir")
        XCTAssertEqual(NativeTerminalSession.pasted("a\r\nb\nc\n", bracketed: false), "a\rb\rc")
        XCTAssertEqual(NativeTerminalSession.pasted("a\nb", bracketed: true), "\u{1B}[200~a\rb\u{1B}[201~")
        XCTAssertEqual(NativeTerminalSession.pasted("a\tb", bracketed: true), "\u{1B}[200~a\tb\u{1B}[201~")
    }

    @MainActor
    func testATabIsNeverTypedAsAKey() {
        XCTAssertEqual(NativeTerminalSession.typed("one\ntwo", in: nil), "one\ntwo")
        for shell in [#"C:\Program Files\PowerShell\7\pwsh.exe"#, "powershell.exe"] {
            XCTAssertEqual(NativeTerminalSession.typed("if (1) {\n\t'a'\n}", in: shell),
                           "Invoke-Expression ('if (1) {\n'+[char]9+'''a''\n}')")
        }
        XCTAssertNil(NativeTerminalSession.typed("a\tb", in: Self.commandPrompt))
        XCTAssertNil(NativeTerminalSession.typed("a\tb", in: nil))
        XCTAssertEqual(Array(PowerShellText.literal("a'\u{301}b").unicodeScalars), Array("'a''\u{301}b'".unicodeScalars))
    }

    func testThePagerIsLeftToPowerShell() {
        let values = ShellLaunchEnvironment(executable: "pwsh.exe", arguments: [], overrides: ["path": "C:\\tools"])
            .windowsEnvironment(base: ["Path": "C:\\Windows", "PAGER": "less"])
        XCTAssertEqual(values["PAGER"], "less")
        XCTAssertEqual(values["GIT_PAGER"], "cat")
        XCTAssertEqual(values["Path"], "C:\\tools")
    }

    private static let commandPrompt = ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#

    @MainActor
    private static func session(launch: ShellLaunchEnvironment, isQuick: Bool = true) -> NativeTerminalSession {
        NativeTerminalSession(workspaceURL: FileManager.default.temporaryDirectory, launch: launch, isQuick: { _ in isQuick })
    }

    @MainActor
    private static func wait(_ isTrue: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(60)
        while !isTrue(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

final class SeenOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8] = []

    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }

    func add(_ more: [UInt8]) { lock.withLock { bytes += more } }
}
