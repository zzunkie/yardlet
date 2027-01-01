import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskShellTests: XCTestCase {
    private static func shells() -> [(name: String, launch: ShellLaunchEnvironment)] {
        ["pwsh", "powershell"].compactMap { name in
            CLIInstallCatalog.windowsTool(named: name, environment: ProcessInfo.processInfo.environment,
                                          lookup: .current).map {
                (name, ShellLaunchEnvironment(executable: ExecutableLookup.current.nativePath($0), arguments: ["-NoLogo", "-NoProfile"]))
            }
        }
    }

    private func shell(_ launch: ShellLaunchEnvironment, in folder: URL = FileManager.default.temporaryDirectory) -> TaskShellProcess {
        let shell = TaskShellProcess(workingDirectory: folder, launch: launch)
        shell.readyTimeout = .seconds(120)
        shell.settlingPeriod = .milliseconds(300)
        shell.settlingLimit = .seconds(3)
        addTeardownBlock { @MainActor in shell.close() }
        return shell
    }

    private func run(_ text: String, in shell: TaskShellProcess, note: String? = nil,
                     stoppingAfter wait: Duration? = nil, stoppingOnceItSays word: String? = nil) async -> ShellCommandResult {
        let command = shell.command(text, note: note)
        return await withCheckedContinuation { done in
            command.onFinish = { done.resume(returning: $0) }
            if let word {
                command.onOutput = { [weak command] in if $0.contains(word) { command?.stop() } }
            }
            command.start()
            guard let wait else { return }
            Task {
                try? await Task.sleep(for: wait)
                command.stop()
            }
        }
    }

    func testAFolderAndAVariableLastFromOneCommandToTheNext() async {
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            let first = await run("$word = '안녕'; Set-Location $env:SystemRoot", in: shell)
            XCTAssertEqual(first.output, "", name)
            XCTAssertNil(first.launchError, name)
            XCTAssertEqual(first.exitCode, 0, name)
            let second = await run("\"$word, $((Get-Location).Path)\"\n'and a second line'", in: shell, note: "(a note)")
            let folder = ProcessInfo.processInfo.environment["SystemRoot"] ?? ""
            XCTAssertEqual(second.output.lowercased(), "(a note)\n안녕, \(folder)\nand a second line".lowercased(), name)
            XCTAssertFalse(shell.hasOwnProcesses, name)
        }
    }

    func testAFailingCommandAndOneThatCannotBeReadSayWhy() async {
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            let failed = await run("cmd /c 'echo no such thing & exit 4'", in: shell)
            XCTAssertEqual(failed.output, "no such thing", name)
            let unreadable = await run("if (", in: shell)
            XCTAssertFalse(unreadable.output.isEmpty, name)
            XCTAssertNil(unreadable.launchError, name)
            let next = await run("'still here'", in: shell)
            XCTAssertEqual(next.output, "still here", name)
        }
    }

    func testAnOlderPowerShellSaysWhatToWriteInsteadOfAChain() async {
        let told = L10n.string("Windows PowerShell 5.1 doesn't know && and ||. Use ; instead, or install PowerShell 7.")
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            for chain in ["'one' && 'two'", "'one' || 'two'"] {
                let chained = await run(chain, in: shell)
                XCTAssertEqual(chained.output.contains(told), name == "powershell", "\(name): \(chained.output)")
            }
            let broken = await run("if (", in: shell)
            XCTAssertFalse(broken.output.contains(told), name)
        }
    }

    func testAShellUnderACompanysLanguageLimitsRunsCommands() async {
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            shell.opening = "$ExecutionContext.SessionState.LanguageMode = 'ConstrainedLanguage'"
            let first = await run("$word = '안녕'; 'one'", in: shell)
            XCTAssertEqual(first.output, "one", name)
            XCTAssertNil(first.launchError, name)
            let second = await run("$word; \"$($ExecutionContext.SessionState.LanguageMode)\"", in: shell)
            XCTAssertEqual(second.output, "안녕\nConstrainedLanguage", name)
            let unreadable = await run("if (", in: shell)
            XCTAssertFalse(unreadable.output.isEmpty, name)
            let next = await run("'still here'", in: shell)
            XCTAssertEqual(next.output, "still here", name)
        }
    }

    func testACommandThatChangesThePromptEnds() async {
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            let changed = await run("function global:prompt { 'mine> ' }; 'changed'", in: shell, stoppingAfter: .seconds(180))
            XCTAssertFalse(changed.wasStopped, name)
            XCTAssertEqual(changed.output, "changed", name)
            let next = await run("'still here'", in: shell, stoppingAfter: .seconds(180))
            XCTAssertFalse(next.wasStopped, name)
            XCTAssertEqual(next.output, "still here", name)
        }
    }

    func testAShellWhoseFolderWasTakenAwayTakesTheNextCommand() async throws {
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            let text = await run("\"${function:__yardlet}\"", in: shell).output.replacingOccurrences(of: "\n", with: "")
            let place = try XCTUnwrap(text.range(of: "yardlet-shell-[0-9A-F-]{36}", options: .regularExpression), name)
            let folder = FileManager.default.temporaryDirectory.appending(path: String(text[place]))
            try FileManager.default.removeItem(at: folder)
            let next = await run("'still here'", in: shell)
            XCTAssertNil(next.launchError, name)
            XCTAssertEqual(next.output, "still here", name)
        }
    }

    func testStoppingACommandKeepsTheShell() async {
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            shell.stopGracePeriod = .seconds(30)
            _ = await run("$kept = 7", in: shell)
            let stopped = await run("ping -n 120 127.0.0.1", in: shell, stoppingOnceItSays: "127.0.0.1")
            XCTAssertTrue(stopped.wasStopped, name)
            XCTAssertFalse(shell.wasReset, name)
            let next = await run("$kept", in: shell)
            XCTAssertEqual(next.output, "7", name)
        }
    }

    func testACommandThatIgnoresTheStopEndsWithItsShell() async throws {
        let launch = try XCTUnwrap(Self.shells().first).launch
        let shell = shell(launch)
        shell.stopGracePeriod = .milliseconds(300)
        _ = await run("'ready'", in: shell)
        let deaf = "[Console]::TreatControlCAsInput = $true; [Console]::Write('deaf'); [Threading.Thread]::Sleep(60000)"
        let stopped = await run(deaf, in: shell, stoppingOnceItSays: "deaf")
        XCTAssertTrue(stopped.wasStopped)
        XCTAssertTrue(shell.wasReset)
        XCTAssertFalse(shell.isAlive)
    }

    func testTheShellsOwnExitEndsTheCommand() async throws {
        let launch = try XCTUnwrap(Self.shells().first).launch
        let shell = shell(launch)
        let left = await run("'bye'; exit 3", in: shell)
        XCTAssertEqual(left.output, "bye")
        XCTAssertEqual(left.exitCode, 3)
        XCTAssertFalse(shell.isAlive)
    }

    func testAMissingFolderIsSaidAndNothingRuns() async throws {
        let launch = try XCTUnwrap(Self.shells().first).launch
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-no-\(UUID().uuidString)")
        let result = await run("'never'", in: shell(launch, in: folder))
        XCTAssertEqual(result.output, "")
        XCTAssertTrue(result.launchError?.contains(folder.lastPathComponent) == true, result.launchError ?? "")
    }

    func testAFolderOnASlowDiskIsLookedForAwayFromTheWindow() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-no-\(UUID().uuidString)")
        let shell = shell(ShellLaunchEnvironment(executable: "C:\\no-shell.exe", arguments: []), in: folder)
        shell.isQuick = { _ in false }
        let command = shell.command("'never'", note: nil)
        var results: [ShellCommandResult] = []
        command.onFinish = { results.append($0) }
        command.start()
        XCTAssertTrue(results.isEmpty)
        XCTAssertTrue(shell.isRunningCommand)
        command.stop()
        XCTAssertEqual(results.map(\.wasStopped), [true])
        let missing = await run("'never'", in: shell)
        XCTAssertTrue(missing.launchError?.contains(folder.lastPathComponent) == true, missing.launchError ?? "")
    }

    func testAShellOnASlowDiskStartsAwayFromTheWindow() async {
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            shell.isQuick = { _ in false }
            let stopped = shell.command("'never'", note: nil)
            var results: [ShellCommandResult] = []
            stopped.onFinish = { results.append($0) }
            stopped.start()
            while !shell.hasStarted { await Task.yield() }
            XCTAssertEqual(shell.processID, 0, name)
            stopped.stop()
            XCTAssertEqual(results.map(\.wasStopped), [true], name)
            let next = await run("'here'", in: shell)
            XCTAssertNil(next.launchError, name)
            XCTAssertEqual(next.output, "here", name)
        }
    }

    func testAShellClosedWhileItStartsOnASlowDiskStaysClosed() async throws {
        for (name, launch) in Self.shells() {
            let shell = shell(launch)
            shell.isQuick = { _ in false }
            shell.command("'never'", note: nil).start()
            while !shell.hasStarted { await Task.yield() }
            shell.close()
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertFalse(shell.isAlive, name)
            XCTAssertEqual(shell.processID, 0, name)
        }
    }

    func testTheNoteOfANewShellWritesFoldersAsWindowsDoes() {
        let shells = TaskShells(launch: .userLoginShell()) { TaskShellProcess(workingDirectory: $0, launch: $1) }
        let task = UUID()
        _ = shells.command("'a'", for: task, in: URL(filePath: #"C:\work\one"#, directoryHint: .isDirectory))
        let moved = shells.command("'b'", for: task, in: URL(filePath: #"C:\work\둘째 폴더"#, directoryHint: .isDirectory))
        XCTAssertEqual((moved as? TaskShellCommand)?.note, #"(new shell in C:\work\둘째 폴더 "# + "\u{2014}"
            + #" the session moved out of C:\work\one, so the environment was reset)"#)
        shells.closeAll()
    }

    func testAShownOutputKeepsItsLastLinesWhileItRuns() {
        XCTAssertEqual(ShellCommandRow.Reading.end(of: "one\ntwo\nthree", lines: 2), "two\nthree")
        XCTAssertEqual(ShellCommandRow.Reading.end(of: "one\ntwo", lines: 5), "one\ntwo")
        let run = ClaudeShellCommandRun(id: UUID(), sessionID: UUID(), command: "ls")
        let message = ClaudeBashMessage(command: "ls", output: "", hasOutput: false)
        XCTAssertEqual(ShellCommandRow.Reading(message, run: run).tone, .note)
        run.state = .failed("no shell")
        XCTAssertEqual(ShellCommandRow.Reading(message, run: run).shown, "no shell")
        XCTAssertEqual(ShellCommandRow.Reading(message, run: run).tone, .failure)
    }

    func testARowOffersItsCommandAndTheOutputItHas() {
        func copies(_ output: String) -> [String] {
            let message = ClaudeBashMessage(command: "ls", output: output, hasOutput: true)
            return ShellCommandRow.Reading(message, run: nil).copies.map(\.text)
        }
        XCTAssertEqual(copies(""), ["ls"])
        XCTAssertEqual(copies("one\ntwo"), ["ls", "one\ntwo"])
    }
}
