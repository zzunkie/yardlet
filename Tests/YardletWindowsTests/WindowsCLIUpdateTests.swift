import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsCLIUpdateTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-cli-update-\(UUID().uuidString)")
    private let suite = "WindowsCLIUpdateTests-\(UUID().uuidString)"

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func testFindsHowEachCLIWasInstalled() throws {
        let codex = try npmInstall(version: "1.0.0")
        let method = CLIInstallDetector.detect(harness: .codex, executable: codex)
        guard case let .npmGlobal(package, npm, folder) = method else { return XCTFail("\(method)") }
        XCTAssertEqual(package, "@openai/codex")
        XCTAssertEqual(native(npm), native(place("npm/npm.cmd")))
        XCTAssertEqual(native(folder), native(place("npm/node_modules/@openai/codex")))
        let plan = CLIUpdatePlan(harness: .codex, launcher: codex, method: method)
        XCTAssertEqual(plan.updateCommand?.arguments.map { $0.lowercased() },
                       ["install", "--global", "--prefix", native(place("npm")), "@openai/codex@latest"])
        XCTAssertEqual(plan.programsReplaced.map(\.lastPathComponent), ["codex.exe"])

        for (harness, path, kind) in [
            (HarnessKind.claudeCode, "home/.local/bin/claude.exe", CLISelfUpdater.Kind.claudeNative),
            (.antigravityCLI, "agy/bin/agy.exe", .antigravity), (.grokBuild, "home/.grok/bin/grok.exe", .grok)
        ] {
            let program = try file(path)
            let method = CLIInstallDetector.detect(harness: harness, executable: program)
            guard case let .selfUpdater(updater) = method, case let .yardletCopy(copied, _) = updater.retention else {
                XCTFail("\(path) \(method)")
                continue
            }
            XCTAssertEqual(updater.kind, kind)
            XCTAssertEqual(native(copied), native(program.standardizedFileURL.resolvingSymlinksInPath()))
            XCTAssertEqual(updater.updateArguments, ["update"])
        }
        let hermes = try file("hermes-agent/venv/Scripts/hermes.exe")
        guard case let .selfUpdater(updater) = CLIInstallDetector.detect(harness: .hermes, executable: hermes) else {
            return XCTFail()
        }
        XCTAssertEqual(updater.retention, .none)
        for path in ["Programs/OpenAI/Codex/bin/codex.exe", "elsewhere/claude.exe", "elsewhere/other.cmd"] {
            let harness: HarnessKind = path.contains("codex") ? .codex : .claudeCode
            XCTAssertEqual(CLIInstallDetector.detect(harness: harness, executable: try file(path)), .manual, path)
        }
    }

    func testAnUpdateThatFailsItsCheckGoesBackToTheCopy() async throws {
        let codex = try npmInstall(version: "1.0.0")
        let script = place("npm/node_modules/@openai/codex/bin/codex.js")
        let runner = Runner { command in
            switch command.arguments.first {
            case "install":
                try? Data("2.0.0".utf8).write(to: script)
                return Self.answer("")
            case "view": return Self.answer("\"2.0.0\"")
            default: return Self.answer((try? String(contentsOf: script, encoding: .utf8)) ?? "")
            }
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let overrides = CLIRuntimeOverrides(defaults: defaults)
        let isOpen = OpenPrograms()
        let center = CLIUpdateCenter(dependencies: .init(
            runtimes: { [.codex: codex] }, busyHarnesses: { [] }, runner: runner, verifier: Verifier(), overrides: overrides,
            defaults: defaults, previousVersionsDirectory: place("cli-previous"), environment: [:],
            isInUse: { _ in isOpen.value }))

        isOpen.value = true
        await center.checkAll()
        XCTAssertEqual(center.row(for: .codex)?.phase, .waitingForTasks)
        XCTAssertFalse(runner.commands.contains { $0.arguments.first == "install" })

        isOpen.value = false
        await center.retryWaiting()
        XCTAssertTrue(runner.commands.contains { $0.arguments.first == "install" })
        XCTAssertEqual(center.notice, CLIUpdateNotice(harness: .codex, failedVersion: "2.0.0", restoredVersion: "1.0.0"))
        let held = overrides.executable(for: .codex, requested: codex)
        XCTAssertEqual(native(held), native(place("cli-previous/codex/1.0.0/codex.cmd")))
        let kept = held.deletingLastPathComponent().appending(path: "node_modules/@openai/codex/bin/codex.js")
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "1.0.0")
        XCTAssertNoThrow(try NPMCommandShim.launch(held, arguments: [], searchPath: native(place("npm"))))
        XCTAssertEqual(native(overrides.executable(for: .claudeCode, requested: codex)), native(codex))
    }

    func testAnUpdateThatWasCutOffIsCheckedAtTheNextStart() async throws {
        for (left, isFound) in [("", false), ("2.0.0", true), ("1.0.0", true)] {
            let codex = try npmInstall(version: "1.0.0")
            let script = place("npm/node_modules/@openai/codex/bin/codex.js")
            let earlier = try XCTUnwrap(UserDefaults(suiteName: suite))
            earlier.removePersistentDomain(forName: suite)
            let atCut = Marks()
            nonisolated(unsafe) let saved = earlier
            let recordsKey = CLIUpdateCenter.recordsKey
            let runner = Runner { command in
                switch command.arguments.first {
                case "install":
                    atCut.records = saved.data(forKey: recordsKey)
                    if left.isEmpty {
                        try? FileManager.default.removeItem(at: script.deletingLastPathComponent())
                    } else {
                        try? Data(left.utf8).write(to: script)
                    }
                    return CLICommandResult(exitCode: 1, stdout: "", stderr: "ended")
                case "view": return Self.answer("\"2.0.0\"")
                default: return Self.answer((try? String(contentsOf: script, encoding: .utf8)) ?? "")
                }
            }
            let first = center(codex, runner: runner, defaults: earlier, overrides: CLIRuntimeOverrides(defaults: nil))
            await first.checkAll()
            XCTAssertNil(first.record(for: .codex)?.running, "an update that ended leaves no mark")

            earlier.set(try XCTUnwrap(atCut.records), forKey: CLIUpdateCenter.recordsKey)
            let overrides = CLIRuntimeOverrides(defaults: nil)
            let next = center(isFound ? codex : nil, runner: runner, defaults: earlier, overrides: overrides)
            XCTAssertEqual(next.record(for: .codex)?.running?.from, "1.0.0")
            XCTAssertEqual(next.record(for: .codex)?.running?.to, "2.0.0")
            await next.checkCutOffUpdates()
            XCTAssertNil(next.record(for: .codex)?.running)
            switch left {
            case "":
                XCTAssertEqual(try String(contentsOf: script, encoding: .utf8), "1.0.0", "the kept files are back in place")
                XCTAssertNil(overrides.entry(for: .codex))
            case "2.0.0":
                XCTAssertEqual(native(overrides.executable(for: .codex, requested: codex)),
                               native(place("cli-previous/codex/1.0.0/codex.cmd")))
            default:
                XCTAssertNil(overrides.entry(for: .codex))
            }
            XCTAssertEqual(next.notice, left == "1.0.0" ? nil
                : CLIUpdateNotice(harness: .codex, failedVersion: "2.0.0", restoredVersion: "1.0.0"), left)
        }
    }

    private func center(_ codex: URL?, runner: Runner, defaults: UserDefaults, overrides: CLIRuntimeOverrides) -> CLIUpdateCenter {
        CLIUpdateCenter(dependencies: .init(
            runtimes: { codex.map { [HarnessKind.codex: $0] } ?? [:] }, busyHarnesses: { [] }, runner: runner, verifier: Verifier(),
            overrides: overrides, defaults: defaults, previousVersionsDirectory: place("cli-previous"), environment: [:]))
    }

    func testARunningProgramCountsAsInUse() throws {
        let system = try XCTUnwrap(ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "SYSTEMROOT" }?.value)
        let program = place("ping.exe")
        try FileManager.default.copyItem(at: URL(filePath: system).appending(path: "System32/PING.EXE"), to: program)
        XCTAssertFalse(WindowsRunningPrograms.contains(program))
        let process = Process()
        process.executableURL = program
        process.arguments = ["-n", "60", "127.0.0.1"]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        XCTAssertTrue(WindowsRunningPrograms.contains(program))
        process.terminate()
        process.waitUntilExit()
        XCTAssertFalse(WindowsRunningPrograms.contains(program))
        XCTAssertFalse(WindowsRunningPrograms.contains(place("missing.exe")))
    }

    private func npmInstall(version: String) throws -> URL {
        try file("npm/npm.cmd")
        try file("npm/node.exe")
        try file("npm/node_modules/@openai/codex/vendor/codex.exe")
        try file("npm/node_modules/@openai/codex/bin/codex.js", version)
        return try file("npm/codex.cmd", [
            "@ECHO off", "GOTO start", ":find_dp0", "SET dp0=%~dp0", "EXIT /b", ":start", "SETLOCAL", "CALL :find_dp0", "",
            "IF EXIST \"%dp0%\\node.exe\" (", "  SET \"_prog=%dp0%\\node.exe\"", ") ELSE (", "  SET \"_prog=node\"",
            "  SET PATHEXT=%PATHEXT:;.JS;=;%", ")", "",
            "endLocal & goto #_undefined_# 2>NUL || title %COMSPEC% & \"%_prog%\"  \"%dp0%\\node_modules\\@openai\\codex\\bin\\codex.js\" %*"
        ].joined(separator: "\r\n"))
    }

    private func place(_ path: String) -> URL { root.appending(path: path) }

    @discardableResult
    private func file(_ path: String, _ content: String = "") throws -> URL {
        let url = place(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    private func native(_ url: URL) -> String { ExecutableLookup.current.nativePath(url).lowercased() }

    nonisolated private static func answer(_ words: String) -> CLICommandResult {
        CLICommandResult(exitCode: 0, stdout: words, stderr: "")
    }

    private final class OpenPrograms: @unchecked Sendable {
        var value = false
    }

    private final class Marks: @unchecked Sendable {
        var records: Data?
    }

    private final class Runner: CLICommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var log: [CLICommand] = []
        private let respond: @Sendable (CLICommand) -> CLICommandResult

        init(_ respond: @escaping @Sendable (CLICommand) -> CLICommandResult) { self.respond = respond }

        var commands: [CLICommand] { lock.withLock { log } }

        func run(_ command: CLICommand) async -> CLICommandResult {
            lock.withLock { log.append(command) }
            return respond(command)
        }
    }

    private struct Verifier: CLIVerifying {
        func canVerify(_ harness: HarnessKind) -> Bool { true }

        func verify(_ harness: HarnessKind, executable: URL) async -> CLIVerification {
            let script = executable.deletingLastPathComponent().appending(path: "node_modules/@openai/codex/bin/codex.js")
            return (try? String(contentsOf: script, encoding: .utf8)) == "1.0.0" ? .passed : .failed("refused")
        }
    }
}
