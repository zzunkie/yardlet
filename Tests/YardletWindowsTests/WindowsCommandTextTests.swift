import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsCommandTextTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 명령 \(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAnOptionKeepsItsEmptyValue() {
        XCTAssertEqual(WindowsCommandLine.keepingEmptyValues(["-p", "--tools", "", "--strict-mcp-config"]),
                       ["-p", "--tools=", "--strict-mcp-config"])
        for arguments in [[], ["-p", "--model", "haiku"], ["--tools=read", ""], ["--", ""], ["-x", ""]] {
            XCTAssertEqual(WindowsCommandLine.keepingEmptyValues(arguments), arguments)
        }
    }

    func testLongInstructionsGoThroughAFile() throws {
        let server = AgentToolServerLaunch(command: "tools.exe", environment: [:], privateDirectory: folder)
        let id = Foundation.UUID(), long = String(repeating: "say \"hi\" 한글\n", count: 4_000)
        XCTAssertNil(server.writeLongInstructions("Keep it short.", for: id))
        XCTAssertNil(server.writeLongInstructions(nil, for: id))
        let file = try XCTUnwrap(server.writeLongInstructions(long, for: id))
        XCTAssertEqual(try String(contentsOf: URL(filePath: file), encoding: .utf8), long)
        func claude(_ text: String, _ file: String?) -> [String] {
            ClaudeProcessTransport.arguments(for: ClaudeLaunchConfiguration(
                providerSessionID: "s", workspaceURL: folder, resumesExistingSession: false,
                agentToolConfigPath: #"C:\tools.json"#, appendSystemPrompt: text, appendSystemPromptPath: file))
        }
        func pi(_ text: String, _ file: String?) -> [String] {
            YardletInstructionsLaunch.piArguments(text, file: file, workspaceURL: folder, environment: [:], homeURL: folder,
                                                  fileExists: { _ in false })
        }
        for (arguments, option) in [(claude(long, file), "--append-system-prompt-file"), (pi(long, file), "--append-system-prompt")] {
            XCTAssertLessThan(WindowsCommandLine.joined(arguments).utf16.count, 32_000)
            let place = try XCTUnwrap(arguments.firstIndex(of: option))
            XCTAssertEqual(arguments[place + 1], file)
        }
        XCTAssertTrue(claude("Keep it short.", nil).contains("--append-system-prompt=Keep it short."))
        XCTAssertEqual(pi("Keep it short.", nil), ["--append-system-prompt", "Keep it short."])
    }

    private func scalars(_ text: String) -> [Unicode.Scalar] { Array(text.unicodeScalars) }

    private func read(_ line: String) -> [String] {
        var count: Int32 = 0
        guard let words = line.withCString(encodedAs: UTF16.self, { CommandLineToArgvW($0, &count) }) else { return [] }
        defer { LocalFree(words) }
        return (0..<Int(count)).compactMap { index in words[index].map { String(decodingCString: $0, as: UTF16.self) } }
    }

    func testAMarkWithAnAccentOnItIsStillQuoted() {
        XCTAssertEqual(scalars(WindowsCommandLine.quoted("a\"\u{301}b")), scalars("\"a\\\"\u{301}b\""))
        XCTAssertEqual(scalars(WindowsCommandLine.quoted("a \u{200D}b")), scalars("\"a \u{200D}b\""))
        XCTAssertEqual(scalars(WindowsCommandLine.quoted("a\\\"\u{FE0F}")), scalars("\"a\\\\\\\"\u{FE0F}\""))
    }

    func testEveryArgumentIsReadBackAsItWas() {
        let arguments = ["", " ", "a b", "C:\\Program Files\\", "\\\\server\\공유 폴더\\", "say \"hi\"", "a\\\"b c", "end\\\\",
                         "한글 😀", "a\tb", "first\r\nsecond", "\"\u{301}x", "a \u{200D}b", "\"\"\"", "--x=\"1 2\"\\",
                         "%PATH% & dir"]
        XCTAssertEqual(read(WindowsCommandLine.joined(["C:\\a b\\x.exe"] + arguments)), ["C:\\a b\\x.exe"] + arguments)
        for argument in arguments {
            XCTAssertEqual(read(WindowsCommandLine.joined(["x.exe", argument])), ["x.exe", argument], argument)
        }
    }

    func testTheVariablesOfAProgramAreSortedAndEndTwice() {
        let block = WindowsEnvironmentBlock.words(["path": "C:\\도구", "Alpha": "", "=C:": "C:\\work", "beta": "x=y",
                                                   "PATHEXT": ".EXE", "A_B": "1", "AAB": "2"])
        XCTAssertEqual(block.split(separator: 0).map { String(decoding: $0, as: UTF16.self) },
                       ["=C:=C:\\work", "AAB=2", "Alpha=", "A_B=1", "beta=x=y", "path=C:\\도구", "PATHEXT=.EXE"])
        XCTAssertEqual(Array(block.suffix(2)), [0, 0])
        XCTAssertEqual(block.filter { $0 == 0 }.count, 8)
    }

    func testAShellGetsOneVariableOfEachName() {
        let shell = ShellLaunchEnvironment(executable: "pwsh", arguments: [], overrides: ["PATH": "D:\\bin", "term": "dumb"])
        XCTAssertEqual(shell.windowsEnvironment(base: ["Path": "C:\\bin", "TERM": "x", "이름": "값"]),
                       ["Path": "D:\\bin", "term": "dumb", "이름": "값", "COLORTERM": "truecolor", "GIT_PAGER": "cat"])
    }

    func testAPythonAnAgentStartsPrintsInUTF8() {
        let windows = ExecutableLookup.windows()
        XCTAssertEqual(RuntimeProcessEnvironment.forProgram(["A": "1"], lookup: windows)["PYTHONIOENCODING"], "utf-8")
        for own in [["pythonioencoding": "cp949"], ["PYTHONUTF8": "0"]] {
            let given = RuntimeProcessEnvironment.forProgram(own, lookup: windows)
            XCTAssertEqual(given.filter { $0.key.lowercased().hasPrefix("python") }, own)
        }
        let terminal = ShellLaunchEnvironment(executable: "pwsh", arguments: []).windowsEnvironment(base: [:])
        XCTAssertNil(terminal["PYTHONIOENCODING"], "The person's own terminal stays as it is")
    }

    func testAnAgentsGitTakesLongPaths() {
        let windows = ExecutableLookup.windows()
        XCTAssertEqual(RuntimeProcessEnvironment.withOwnDefaults(["PYTHONUTF8": "1"], lookup: windows),
                       ["PYTHONUTF8": "1", "GIT_CONFIG_PARAMETERS": "'core.longpaths=true'"])
        let given = RuntimeProcessEnvironment.withOwnDefaults(
            ["PYTHONUTF8": "1", "Git_Config_Parameters": "'user.name=Fixture'"], lookup: windows)
        XCTAssertEqual(given.count, 2)
        XCTAssertEqual(windows.value(of: "GIT_CONFIG_PARAMETERS", in: given), "'user.name=Fixture' 'core.longpaths=true'")
        XCTAssertEqual(RuntimeProcessEnvironment.withOwnDefaults(given, lookup: windows), given)
        let refused = ["PYTHONUTF8": "1", "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.longPaths", "GIT_CONFIG_VALUE_0": "false"]
        XCTAssertEqual(RuntimeProcessEnvironment.withOwnDefaults(refused, lookup: windows), refused)
        let git = GitExecutableLocator.environment(for: URL(filePath: #"C:\Git\cmd\git.exe"#))
        XCTAssertEqual(Set(git.filter { $0.key.hasPrefix("GIT_CONFIG_KEY_") }.values).intersection(["core.longpaths", "core.fsmonitor"]).count, 2)
        let terminal = ShellLaunchEnvironment(executable: "pwsh", arguments: []).windowsEnvironment(base: [:])
        XCTAssertNil(terminal["GIT_CONFIG_PARAMETERS"], "The person's own terminal stays as it is")
    }

    func testADefaultAccountIsKnownByItsFolderUnlessAKeyIsSet() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "default-accounts-\(Foundation.UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let pi = home.appending(path: ".pi/agent")
        try FileManager.default.createDirectory(at: pi, withIntermediateDirectories: true)
        try Data(#"{"defaultProvider": "anthropic"}"#.utf8).write(to: pi.appending(path: "settings.json"))
        for harness in [HarnessKind.pi, .hermes, .kimiCode, .grokBuild, .openCode] {
            func account(_ environment: [String: String]) -> AccountRegistration {
                AccountRegistration.folder(harness: harness, connection: nil, home: home, environment: environment)
            }
            XCTAssertNotEqual(account([:]), .unverified, harness.rawValue)
            XCTAssertEqual(account(["OPENAI_API_KEY": "made up"]), .unverified, harness.rawValue)
        }
    }

    func testNoQuoteEndsAPowerShellText() {
        for quote in ["'", "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}"] {
            XCTAssertEqual(PowerShellText.literal("a\(quote); calc"), "'a\(quote)\(quote); calc'")
        }
        XCTAssertEqual(PowerShellText.literal(""), "''")
        XCTAssertEqual(PowerShellText.literal("$x `n \"가\" 😀"), "'$x `n \"가\" 😀'")
    }

    func testKeysAreSpelledOutForPowerShell() {
        XCTAssertEqual(PowerShellText.typed("it's"), "'it''s'")
        XCTAssertEqual(PowerShellText.typed("a\r\nb"), "'a\r\nb'")
        XCTAssertEqual(PowerShellText.typed("\t"), "(''+[char]9+'')")
        XCTAssertEqual(PowerShellText.typed("a\u{1B}[0m\u{7F}'"), "('a'+[char]27+'[0m'+[char]127+'''')")
        XCTAssertEqual(PowerShellText.typed("\u{0}\u{9B}"), "(''+[char]0+''+[char]155+'')")
    }

    @MainActor
    func testACommandWithKeysIsTypedIntoPowerShellOnly() {
        XCTAssertEqual(NativeTerminalSession.typed("echo '가' 😀", in: "cmd.exe"), "echo '가' 😀")
        XCTAssertEqual(NativeTerminalSession.typed("a\tb", in: "C:/Program Files/PowerShell/7/PWSH.EXE"),
                       "Invoke-Expression ('a'+[char]9+'b')")
        XCTAssertNil(NativeTerminalSession.typed("a\u{3}b", in: "C:\\Tools\\pwsh.exe\\bash.exe"))
    }

    private func make(_ path: String) throws -> URL {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
        return file
    }

    private func bash(_ environment: [String: String]) -> String? {
        WindowsGitBash.program(environment: environment, lookup: .windows())
    }

    func testTheGitBashAPersonNamedComesFirst() throws {
        let named = try make("내 도구/bash.exe"), git = try make("Git/cmd/git.exe"), own = try make("Git/bin/bash.exe")
        let path = git.deletingLastPathComponent().nativePath
        XCTAssertEqual(bash(["claude_code_git_bash_path": named.nativePath, "PATH": path]), named.nativePath)
        for missing in ["", folder.appending(path: "gone/bash.exe").nativePath, folder.nativePath] {
            XCTAssertEqual(bash(["CLAUDE_CODE_GIT_BASH_PATH": missing, "Path": path]), own.nativePath, missing)
        }
    }

    func testGitBashIsNotSearchedOnTheNetwork() {
        let path = WindowsGitBash.quickPath(in: ["Path": "\\\\made-up\\tools;C:\\tools;//made-up/more;C:\\more"], .windows())
        XCTAssertEqual(path, "C:\\tools;C:\\more")
    }

    func testGitBashIsFoundBesideAnyOfGitsFolders() throws {
        let bash = try make("Git/bin/bash.exe")
        for place in ["Git/cmd/git.exe", "Git/bin/git.exe", "Git/mingw64/bin/git.exe"] {
            let folder = try make(place).deletingLastPathComponent()
            XCTAssertEqual(self.bash(["Path": "C:\\nowhere;" + folder.nativePath]), bash.nativePath, place)
        }
    }

    func testGitBashIsFoundWhereItIsInstalled() throws {
        XCTAssertNil(bash([:]))
        XCTAssertNil(bash(["ProgramFiles": folder.nativePath, "LOCALAPPDATA": folder.nativePath]))
        let personal = try make("Programs/Git/bin/bash.exe")
        XCTAssertEqual(bash(["ProgramFiles": folder.nativePath, "LocalAppData": folder.nativePath]), personal.nativePath)
        let common = try make("Git/bin/bash.exe")
        XCTAssertEqual(bash(["ProgramFiles": folder.nativePath, "LocalAppData": folder.nativePath]), common.nativePath)
    }
}
