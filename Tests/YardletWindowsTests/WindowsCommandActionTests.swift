import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsCommandActionTests: XCTestCase {
    private func command(_ text: String, _ shell: ConversationCommandShell? = .bash) -> AgentCommandInTerminal? {
        AgentCommandInTerminal(ConversationCommand(command: text, status: "completed", shell: shell))
    }

    func testABashCommandGoesThroughGitBashUnlessPowerShellReadsItTheSame() {
        XCTAssertNil(command(" \n"))
        for same in ["git status", "npm test", "git add a.txt\ngit commit --amend", "git commit -m \"로그인 수정\"",
                     "git commit -m 'Fix it - now'", "git log -5 --since=yesterday HEAD~1", "git show HEAD:src/a.ts",
                     "cd \"C:/my work\"", "npm install left-pad@1.3.0 --registry=https://example.com/npm"] {
            XCTAssertEqual(command(same)?.needsBash, false, same)
            XCTAssertEqual(command(same)?.text(bash: nil, terminal: "pwsh.exe"), same)
        }
        for other in ["ls -la", "git log | head", "FOO=1 npm test", "cd /c/work", "echo \"$HOME\"", "git status && npm test",
                      "git stash pop stash@{0}", "git add src/{a,b}.ts", "rg foo *.swift", "git commit -m 'Fix \"a b\" here'",
                      "git commit -m \"\"", "git show HEAD^", "npm run test -- --watch", "gh pr list --assignee @me",
                      "gh pr list --json number,title", "docker run -v data:/var/lib db", "npm config set prefix=~/npm",
                      "git config -f.git/config a", "tar -xzf a.tgz", "git commit\t-v", "git status\r\ngit diff"] {
            XCTAssertEqual(command(other)?.needsBash, true, other)
            XCTAssertNil(command(other)?.text(bash: nil, terminal: "pwsh.exe"), other)
        }
        let powerShellInBash = "powershell -Command 'Get-ChildItem | Select Name'"
        XCTAssertEqual(command(powerShellInBash)?.script, powerShellInBash)
        XCTAssertEqual(command(powerShellInBash)?.needsBash, true)
        XCTAssertEqual(command("bash -lc 'rm -rf build && ls'", nil)?.text(bash: "bash.exe", terminal: "pwsh.exe"),
                       "& 'bash.exe' -c 'rm -rf build && ls'")
        XCTAssertEqual(command("/bin/zsh -lc 'git status'", nil)?.text(bash: nil, terminal: "pwsh.exe"), "git status")
        XCTAssertEqual(command("echo 'a b'")?.text(bash: #"C:\Git\bin\bash.exe"#, terminal: #"C:\pwsh.exe"#),
                       #"& 'C:\Git\bin\bash.exe' -c 'echo ''a b'''"#)
        XCTAssertEqual(command(#"echo "a b""#)?.text(bash: "bash.exe", terminal: #"C:\v1.0\powershell.exe"#),
                       #"& 'bash.exe' -c 'echo \"a b\"'"#)
    }

    func testATabInAScriptForGitBashIsNotTyped() {
        XCTAssertEqual(command("cat <<'E'\n\tx\nE")?.text(bash: "bash.exe", terminal: "pwsh.exe"),
                       "& 'bash.exe' -c ('cat <<''E''\n'+[char]9+'x\nE')")
    }

    func testAPowerShellCommandRunsAsItIs() {
        XCTAssertEqual(command("ls | select -First 1", .powerShell)?.text(bash: nil, terminal: "pwsh.exe"),
                       "ls | select -First 1")
        let bashInPowerShell = "bash -lc 'ls -la | grep x'"
        XCTAssertEqual(command(bashInPowerShell, .powerShell)?.text(bash: nil, terminal: "pwsh.exe"), bashInPowerShell)
        XCTAssertEqual(command(#"'C:\WINDOWS\powershell.exe' -Command 'Get-Date | Out-String'"#, nil)?.script,
                       "Get-Date | Out-String")
        XCTAssertEqual(command(#"'C:\Program Files\tool.exe' run"#, nil)?.script, #"& 'C:\Program Files\tool.exe' run"#)
    }

    func testACodeBlockForAUnixShellRunsAsAnAgentsBashCommandDoes() {
        for language in ["bash", "sh", "zsh title=setup", "Shell", "text", nil] {
            let same = AgentCommandInTerminal(language: language, code: "git status\nnpm test\n")
            XCTAssertEqual(same?.text(bash: nil, terminal: "pwsh.exe"), "git status\nnpm test", language ?? "")
            for other in ["git stash pop stash@{0}", "rm -rf build", "ls -la", "./scripts/test.sh"] {
                let command = AgentCommandInTerminal(language: language, code: other)
                XCTAssertEqual(command?.text(bash: "bash.exe", terminal: "pwsh.exe"), "& 'bash.exe' -c '\(other)'",
                               language ?? "")
                XCTAssertNil(command?.text(bash: nil, terminal: "pwsh.exe"), language ?? "")
            }
        }
        XCTAssertEqual(AgentCommandInTerminal(language: "bash", code: "export NAME=1 && ./run")?.needsBash, true)
        XCTAssertEqual(AgentCommandInTerminal(language: "console", code: "$ git status\nclean")?.needsBash, false)
        XCTAssertEqual(AgentCommandInTerminal(language: "console", code: "$ cat a | grep b\nb")?
            .text(bash: "bash.exe", terminal: "pwsh.exe"), "& 'bash.exe' -c 'cat a | grep b'")
        XCTAssertNil(AgentCommandInTerminal(language: nil, code: "npm install && npm test"))
        XCTAssertNil(AgentCommandInTerminal(language: "swift", code: "print(1)"))
    }

    func testACodeBlockForPowerShellRunsAsItIs() {
        for language in ["powershell", "pwsh", "PS1 title=setup"] {
            for code in ["ls | select -First 1", "rm -r build", "bash -lc 'ls -la'"] {
                XCTAssertEqual(AgentCommandInTerminal(language: language, code: code)?.text(bash: nil, terminal: "pwsh.exe"),
                               code, language)
            }
        }
        XCTAssertEqual(AgentCommandInTerminal(language: "bash", code: "powershell -Command 'Get-Date'")?
            .text(bash: "bash.exe", terminal: "pwsh.exe"), "& 'bash.exe' -c 'powershell -Command ''Get-Date'''")
    }

    func testABlockOfOneWindowsToolIsACommandWithoutSayingSo() {
        for code in ["winget install Git.Git", "dotnet build", "choco install nodejs", "scoop install ripgrep"] {
            XCTAssertEqual(AgentCommandInTerminal(language: nil, code: code)?.text(bash: nil, terminal: "pwsh.exe"), code)
        }
    }

    func testACodeBlockForTheCommandPromptRunsInIt() {
        func typed(_ code: String, _ language: String = "cmd") -> String? {
            AgentCommandInTerminal(language: language, code: code)?.text(bash: nil, terminal: "pwsh.exe")
        }
        for language in ["cmd", "bat", "batch", "dos"] { XCTAssertEqual(typed("npm test\n", language), "npm test", language) }
        XCTAssertEqual(typed("dir /b *.txt"), "cmd /c 'dir /b *.txt'")
        XCTAssertEqual(typed(#"C:\work>copy a.txt b.txt && echo it's done"#), "cmd /c 'copy a.txt b.txt && echo it''s done'")
        for prompted in [#"C:\my work>dir"#, #"C:\>dir"#, #"C:\work> dir"#, "> dir"] {
            XCTAssertEqual(typed(prompted), "cmd /c 'dir'", prompted)
        }
        XCTAssertEqual(typed("> npm test"), "npm test")
        XCTAssertEqual(typed("cd work"), "cd work")
        for redirected in [#"C:\tools\list.exe > run.bat"#, #"C:\tools\list.exe>run.bat"#, #"C:\tools\list.exe /q>out.txt"#,
                           #"C:\tools\list > out.txt"#, #"C:\Python312\python.exe dump.py > data.json"#] {
            XCTAssertEqual(typed(redirected), "cmd /c '\(redirected)'")
        }
        for left in ["cd work\nnpm test", "set NAME=1", "@echo off", ":again", "pushd ..", "rem nothing", "", " \n",
                     #"copy "a b.txt" c.txt"#, "copy a.txt ^", #"cd C:\work"#, #"cd /d D:\work"#, "D:",
                     #"venv\Scripts\activate"#, #"call venv\Scripts\activate.bat"#, "for %%i in (*.txt) do echo %%i",
                     "echo %~dp0build", "echo %1", "echo %*", "> out.txt echo hi", ">> out.txt echo hi",
                     #"C:\work>setup.exe /quiet"#, #"C:\tools\list>out.txt"#, #"C:\work>"#] {
            XCTAssertNil(typed(left), left)
        }
    }

    func testAPromptOfPowerShellIsNotPartOfTheCommand() {
        XCTAssertEqual(AgentCommandInTerminal(language: "console", code: #"PS C:\work> git status"# + "\nclean")?
            .text(bash: nil, terminal: "pwsh.exe"), "git status")
        for language in ["powershell", "console", "text", nil] {
            XCTAssertEqual(AgentCommandInTerminal(language: language, code: "PS> ls | select -First 1\n\nPS> Get-Date\r\nPS>")?
                .text(bash: nil, terminal: "pwsh.exe"), "ls | select -First 1\nGet-Date", language ?? "")
        }
        XCTAssertEqual(AgentCommandInTerminal(language: "powershell", code: #"(venv) PS C:\work> python a.py"#)?
            .text(bash: nil, terminal: "pwsh.exe"), "python a.py")
        for open in ["git commit -m \"first line", "git add a.txt,", "$a =", "git add . &&"] {
            XCTAssertNil(AgentCommandInTerminal(language: "powershell", code: "PS> \(open)\nrest\nPS> git push"), open)
        }
        XCTAssertNil(AgentCommandInTerminal(language: "swift", code: "PS> ls"))
        XCTAssertNil(AgentCommandInTerminal(language: "powershell", code: "PS C:\\> git log `\n  --oneline"))
        XCTAssertNil(AgentCommandInTerminal(language: "powershell", code: "PS C:\\> foreach ($a in 1..2) {\n>> $a\n>> }"))
    }

    func testGitBashIsFoundOnceItIsInstalled() {
        var search = WindowsGitBash.Search(), looks = 0
        let start = ContinuousClock.now
        func found(after seconds: Int, _ answer: String?) -> String? {
            search.program(now: start + .seconds(seconds)) {
                looks += 1
                return answer
            }
        }
        XCTAssertNil(found(after: 0, nil))
        XCTAssertNil(found(after: 29, "bash.exe"))
        XCTAssertEqual(looks, 1)
        XCTAssertEqual(found(after: 30, "bash.exe"), "bash.exe")
        XCTAssertEqual(found(after: 90, nil), "bash.exe")
        XCTAssertEqual(looks, 2)
    }

    func testGitBashGetsTheScriptWithItsQuotes() throws {
        guard let bash = WindowsGitBash.program() else { throw XCTSkip("Git Bash is not installed") }
        let script = #"printf '%s|' "a \"b\" c" 'd''e' "\\x\\" "$((1 + 2))" it’s"# + " 'x\ty'"
        let expected = #"a "b" c|de|\x\|3|it’s|"# + "x\ty|"
        let lookup = ExecutableLookup.current
        for name in ["pwsh", "powershell"] {
            guard let shell = CLIInstallCatalog.windowsTool(
                named: name, environment: ProcessInfo.processInfo.environment, lookup: lookup) else { continue }
            let terminal = lookup.nativePath(shell)
            let line = try XCTUnwrap(command(script)?.text(bash: bash, terminal: terminal))
            let process = Process()
            process.executableURL = shell
            process.arguments = ["-NoLogo", "-NoProfile", "-NonInteractive", "-EncodedCommand",
                                 Data(("[Console]::OutputEncoding = [Text.Encoding]::UTF8; " + line).utf16.flatMap {
                                     [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)]
                                 }).base64EncodedString()]
            let input = Pipe(), output = Pipe(), errors = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            try input.fileHandleForWriting.close()
            try process.run()
            let written = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: written, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertEqual(text, expected, name)
        }
    }
}
