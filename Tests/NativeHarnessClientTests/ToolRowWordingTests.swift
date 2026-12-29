import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ToolRowWordingTests: XCTestCase {
    private let en: ConversationLineWording.Localize = { L10n.string($0, languageCode: "en") }
    private let ko: ConversationLineWording.Localize = { L10n.string($0, languageCode: "ko") }

    func testCodexReadsAFileByItsName() {
        let read = ConversationCommandAction.read(name: "Parser.swift", path: "/repo/Sources/Parser.swift",
                                                  command: "sed -n '1,200p' Sources/Parser.swift")
        XCTAssertEqual(ConversationLineWording.codex(read, phase: .completed, localize: en),
                       ConversationLineWords(verb: "Read", trailing: "Parser.swift"))
        XCTAssertEqual(ConversationLineWording.codex(read, phase: .completed, localize: ko),
                       ConversationLineWords(leading: "Parser.swift", verb: "읽음"))
        XCTAssertEqual(ConversationLineWording.codex(read, phase: .running, localize: en).text, "Reading Parser.swift")
        XCTAssertEqual(ConversationLineWording.codex(read, phase: .running, localize: ko).text, "Parser.swift 읽는 중")
        XCTAssertEqual(ConversationLineWording.codex(read, phase: .failed, localize: en).text, "Read Parser.swift")
        XCTAssertEqual(ConversationLineWording.codex(.read(name: " ./a.swift ", path: nil, command: "cat ./a.swift"),
                                                     phase: .completed, localize: en).text, "Read a.swift")
    }

    func testCodexSearchesForTheQueryInThePath() {
        let both = ConversationCommandAction.search(query: "TODO", path: "./Sources", command: "rg TODO Sources")
        XCTAssertEqual(ConversationLineWording.codex(both, phase: .completed, localize: en),
                       ConversationLineWords(verb: "Searched", trailing: "for TODO in Sources"))
        XCTAssertEqual(ConversationLineWording.codex(both, phase: .completed, localize: ko),
                       ConversationLineWords(leading: "Sources에서 TODO", verb: "검색함"))
        XCTAssertEqual(ConversationLineWording.codex(both, phase: .running, localize: en).text,
                       "Searching for TODO in Sources")
        XCTAssertEqual(ConversationLineWording.codex(both, phase: .running, localize: ko).text, "Sources에서 TODO 검색 중")

        let query = ConversationCommandAction.search(query: "parseArray", path: nil, command: "rg parseArray")
        XCTAssertEqual(ConversationLineWording.codex(query, phase: .completed, localize: en).text, "Searched for parseArray")
        XCTAssertEqual(ConversationLineWording.codex(query, phase: .completed, localize: ko).text, "parseArray 검색함")

        let files = ConversationCommandAction.search(query: nil, path: nil, command: "rg --files")
        XCTAssertEqual(ConversationLineWording.codex(files, phase: .completed, localize: en).text, "Searched for files")
        XCTAssertEqual(ConversationLineWording.codex(files, phase: .running, localize: ko).text, "파일 검색 중")
    }

    func testCodexListsFilesInTheFolder() {
        let folder = ConversationCommandAction.listFiles(path: "Sources", command: "ls Sources")
        XCTAssertEqual(ConversationLineWording.codex(folder, phase: .completed, localize: en).text,
                       "Listed files in Sources")
        XCTAssertEqual(ConversationLineWording.codex(folder, phase: .completed, localize: ko).text,
                       "Sources의 파일 목록 확인함")
        XCTAssertEqual(ConversationLineWording.codex(folder, phase: .running, localize: en).text,
                       "Listing files in Sources")
        let here = ConversationCommandAction.listFiles(path: nil, command: "ls")
        XCTAssertEqual(ConversationLineWording.codex(here, phase: .completed, localize: en).text, "Listed files")
        XCTAssertEqual(ConversationLineWording.codex(here, phase: .completed, localize: ko).text, "파일 목록 확인함")
    }

    func testCodexRunsAnUnknownCommand() {
        let unknown = ConversationCommandAction.unknown(command: "python3 - <<'PY'\nprint(1)\nPY")
        XCTAssertEqual(ConversationLineWording.codex(unknown, phase: .completed, localize: en),
                       ConversationLineWords(verb: "Ran", trailing: "python3 - <<'PY' print(1) PY"))
        XCTAssertEqual(ConversationLineWording.codex(unknown, phase: .completed, localize: ko),
                       ConversationLineWords(leading: "python3 - <<'PY' print(1) PY", verb: "실행됨"))
        XCTAssertEqual(ConversationLineWording.codex(unknown, phase: .running, localize: en).text,
                       "Running python3 - <<'PY' print(1) PY")
        XCTAssertEqual(ConversationLineWording.codex(unknown, phase: .running, localize: ko).text,
                       "python3 - <<'PY' print(1) PY 실행 중")
        XCTAssertEqual(ConversationLineWording.codex(unknown, phase: .stopped, localize: en).text,
                       "Stopped python3 - <<'PY' print(1) PY")
        XCTAssertEqual(ConversationLineWording.codex(unknown, phase: .failed, localize: en).text,
                       "Ran python3 - <<'PY' print(1) PY")
        let script = "python3 - <<'PY'\n" + String(repeating: "x  =\t1\n", count: 50_000) + "PY"
        XCTAssertEqual(ConversationLineWording.codex(.unknown(command: script), phase: .completed, localize: en),
                       ConversationLineWords(verb: "Ran", trailing: String(("python3 - <<'PY' "
                           + String(repeating: "x = 1 ", count: 70)).prefix(400)) + "…"))
        XCTAssertEqual(ConversationLineWording.codex(.unknown(command: "  "), phase: .completed, localize: en).text,
                       "Ran command")
        XCTAssertEqual(ConversationLineWording.codex(.unknown(command: ""), phase: .running, localize: ko).text,
                       "명령 실행 중")
    }

    func testCodexCommandActionsReadAsOneLineEach() {
        let actions = ConversationCommandAction.actions(from: [
            .object(["type": .string("read"), "command": .string("cat a.swift"), "name": .string("a.swift"),
                     "path": .string("/repo/a.swift")]),
            .object(["type": .string("read"), "command": .string("cat b.swift"), "name": .string("b.swift"),
                     "path": .string("/repo/b.swift")]),
            .object(["type": .string("listFiles"), "command": .string("ls"), "path": .null]),
            .object(["type": .string("search"), "command": .string("rg x"), "query": .string("x"), "path": .null]),
            .object(["type": .string("format"), "command": .string("swift format")]),
            .object(["command": .string("no type")])
        ])
        XCTAssertEqual(actions, [
            .read(name: "a.swift", path: "/repo/a.swift", command: "cat a.swift"),
            .read(name: "b.swift", path: "/repo/b.swift", command: "cat b.swift"),
            .listFiles(path: nil, command: "ls"),
            .search(query: "x", path: nil, command: "rg x"),
            .unknown(command: "swift format")
        ])
        let command = ConversationCommand(command: "/bin/zsh -lc 'cat a.swift && cat b.swift'", status: "completed",
                                          actions: Array(actions.prefix(2)))
        XCTAssertEqual(ConversationLineWording.command(command, phase: .completed, harness: .codex, localize: en).map(\.text),
                       ["Read a.swift", "Read b.swift"])

        var declined = command
        declined.status = "declined"
        XCTAssertEqual(ConversationLineWording.command(declined, phase: .failed, harness: .codex, localize: en).map(\.text),
                       ["Denied cat a.swift && cat b.swift"])
        XCTAssertEqual(ConversationLineWording.command(declined, phase: .failed, harness: .codex, localize: ko),
                       [ConversationLineWords(leading: "cat a.swift && cat b.swift", verb: "거부됨")])
        XCTAssertEqual(ko("codex.row.denied").replacingOccurrences(of: "%@ ", with: "")
                        .replacingOccurrences(of: "<verb>", with: "").replacingOccurrences(of: "</verb>", with: ""),
                       ko("Denied"), "The row's word is the card's")
    }

    func testTheWrapperComesOffOnlyInItsExactShape() {
        let wrapped: [(String, String)] = [
            ("/bin/zsh -lc 'echo hi'", "echo hi"),
            (#"/bin/zsh -lc "sed -n '1,200p' Sources/Parser.swift""#, "sed -n '1,200p' Sources/Parser.swift"),
            ("/bin/bash -lc 'swift test'", "swift test"),
            ("zsh -lc ls", "ls"),
            ("bash -lc git-status", "git-status"),
            (#"/bin/zsh -lc 'python3 - <<'"'"'PY'"'"'"# + "\nprint(1)\nPY'", "python3 - <<'PY'\nprint(1)\nPY"),
            (#"/bin/zsh -lc 'it'\''s'"#, "it's"),
            (#"/bin/zsh -lc "echo \"hi\" \$HOME \\ \`date\`""#, #"echo "hi" $HOME \ `date`"#),
            (#"'C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe' -Command 'Get-ChildItem $HOME'"#,
             "Get-ChildItem $HOME"),
            (#"'C:\Program Files\PowerShell\7\pwsh.exe' -NoLogo -NoProfile -Command "echo 'a b'""#, "echo 'a b'"),
            ("pwsh -c Get-Date", "Get-Date"),
            ("powershell.exe -Command 'try { [Console]::OutputEncoding=[System.Text.Encoding]::UTF8 } catch {}\nGet-Date'",
             "Get-Date")
        ]
        for (command, inner) in wrapped {
            XCTAssertEqual(CodexShellCommand.innerScript(of: command), inner, command)
            XCTAssertEqual(CodexShellCommand.displayed(command), inner, command)
        }
        let lookAlikes = [
            "/bin/zsh -c 'echo hi'",
            "/bin/sh -lc 'echo hi'",
            "/usr/local/bin/zsh -lc 'echo hi'",
            "/bin/zsh  -lc 'echo hi'",
            "/bin/zsh -lcx 'echo hi'",
            "/bin/zsh -lc 'echo hi' extra",
            "/bin/zsh -lc 'echo hi'; rm -rf x",
            "/bin/zsh -lc echo hi",
            "/bin/zsh -lc 'echo hi",
            "/bin/zsh -lc \"echo $HOME\"",
            "/bin/zsh -lc \"echo `date`\"",
            "/bin/zsh -lc a|b",
            "/bin/zsh -lc ''",
            "/bin/zsh -lc ",
            "echo /bin/zsh -lc 'echo hi'",
            "pwsh -File build.ps1",
            "pwsh -Command",
            "pwsh -Command 'Get-Date' extra",
            "pwsh -Command 'Get-Date'; Remove-Item x",
            "pwsh -EncodedCommand ZQ==",
            #"C:\tools\pwsh.exe -Command Get-Date"#,
            "my-pwsh -Command Get-Date",
            "swift test"
        ]
        for command in lookAlikes {
            XCTAssertNil(CodexShellCommand.innerScript(of: command), command)
            XCTAssertEqual(CodexShellCommand.displayed(command), command, command)
        }
    }

    func testACommandWithoutActionsReadsItsInnerCommand() {
        func words(_ command: String) -> String {
            ConversationLineWording.command(ConversationCommand(command: command, status: "completed"),
                                            phase: .completed, harness: .codex, localize: en).map(\.text).joined()
        }
        XCTAssertEqual(words("/bin/zsh -lc 'swift build'"), "Ran swift build")
        XCTAssertEqual(words("/bin/zsh -c 'swift build'"), "Ran /bin/zsh -c 'swift build'")
        XCTAssertEqual(words(#"/bin/zsh -lc 'echo "$1"' _ hi"#), #"Ran /bin/zsh -lc 'echo "$1"' _ hi"#)
        XCTAssertEqual(ConversationLineWording.codex(.unknown(command: "bash -lc 'cd Sources && make'"),
                                                     phase: .completed, localize: en).text, "Ran cd Sources && make")
    }

    func testRunInTerminalHandsOffTheCommandAsItRan() throws {
        let original = #"/bin/zsh -lc "rg -n 'TODO' Sources | head -5""#
        let command = ConversationCommand(command: original, workingDirectory: "/tmp/yardlet", status: "failed",
                                          output: "Sources/A.swift:3: TODO\n", exitCode: 2,
                                          actions: [.unknown(command: "rg -n 'TODO' Sources | head -5")])
        var ran: [String] = []
        let line = ConversationWorkLine(
            item: ConversationItem(id: "c1", kind: .command(command), phase: .failed,
                                   source: .transcript(TranscriptEntry(content: .plan(""))), copyDetails: "details"),
            harness: .codex, workspaceURL: URL(filePath: "/tmp/yardlet"), runInTerminal: { ran.append($0) }
        )
        let host = WindowlessRender.Host(line.frame(width: 640, height: 220, alignment: .top),
                                         size: NSSize(width: 640, height: 220), appearance: .light)
        defer { host.close() }
        host.settle()
        let elements = host.accessibilityElements()
        let words = ConversationLineWording.codex(.unknown(command: "rg -n 'TODO' Sources | head -5"), phase: .failed)
        XCTAssertTrue(elements.contains(label: words.text + ", " + L10n.string("Failed"), value: L10n.string("Expanded")), "a failed one opens: \(elements)")
        XCTAssertTrue(elements.contains { $0.label == original || $0.value == original }, "the whole command: \(elements)")
        XCTAssertTrue(elements.contains { $0.label == L10n.format("Exit code %lld", 2) || $0.value == L10n.format("Exit code %lld", 2) },
                      "\(elements)")
        XCTAssertEqual(host.hosting.pressElements(labelled: L10n.string("Run in terminal")), 1, "\(elements)")
        XCTAssertEqual(ran, [original])
    }

    func testClaudeWordsEachTool() {
        let cases: [(String, [String: Any], ConversationItemPhase, String, String)] = [
            ("Read", ["file_path": "/repo/Sources/Parser.swift", "offset": 10], .completed,
             "Read Parser.swift", "읽음 Parser.swift"),
            ("Read", ["file_path": "/repo/Sources/Parser.swift"], .running, "Reading Parser.swift", "읽는 중 Parser.swift"),
            ("Read", ["file_path": "/repo/missing.swift"], .failed, "Failed to read missing.swift", "읽기 실패 missing.swift"),
            ("Read", ["file_path": "/repo/Sources/Parser.swift"], .stopped, "Read Parser.swift Stopped",
             "읽음 Parser.swift 중지됨"),
            ("Write", ["file_path": "/repo/notes.md"], .completed, "Created notes.md", "생성됨 notes.md"),
            ("Edit", ["file_path": "/repo/calc.py", "old_string": "a"], .completed, "Edited calc.py", "수정됨 calc.py"),
            ("MultiEdit", ["file_path": "/repo/calc.py", "edits": [["old_string": "a", "new_string": "b"]]], .running,
             "Editing calc.py", "편집 중 calc.py"),
            ("NotebookEdit", ["notebook_path": "/repo/plots.ipynb", "new_source": "x"], .completed,
             "Edited plots.ipynb", "수정됨 plots.ipynb"),
            ("Grep", ["pattern": "TODO", "path": "Sources", "output_mode": "content"], .completed,
             "Searched TODO", "검색됨 TODO"),
            ("Glob", ["pattern": "**/*.swift"], .running, "Searching **/*.swift", "검색 중 **/*.swift"),
            ("LS", ["path": "/repo/Sources"], .completed, "Listed /repo/Sources", "목록 조회됨 /repo/Sources"),
            ("WebFetch", ["url": "https://example.com/docs", "prompt": "Summarize"], .completed,
             "Fetched https://example.com/docs", "가져옴 https://example.com/docs"),
            ("WebSearch", ["query": "swift regex lookbehind"], .running, "Searching web swift regex lookbehind",
             "웹 검색 중 swift regex lookbehind"),
            ("Task", ["prompt": "Look\n\nat it", "subagent_type": "general", "description": "Run the parser tests"],
             .completed, "Ran the parser tests", "Ran the parser tests"),
            ("Agent", ["prompt": "Look", "subagent_type": "general"], .completed, "Ran agent", "에이전트 실행함"),
            ("Skill", ["skill": "commit"], .completed, "Ran skill /commit", "Skill 실행됨 /commit"),
            ("TodoWrite", ["todos": [["content": "Fix", "status": "pending"]]], .completed, "Updated todos", "할 일 업데이트됨"),
            ("TodoWrite", ["todos": [["content": "Fix", "status": "pending"]]], .failed, "Failed to update todos", "할 일 업데이트 실패"),
            ("TodoWrite", ["todos": [Any]()], .completed, "Cleared todos", "할 일 지워짐"),
            ("TodoWrite", ["todos": [Any]()], .failed, "Failed to update todos", "할 일 업데이트 실패"),
            ("mcp__github__create_issue", ["title": "Bug"], .failed, "github: create issue", "github: create issue"),
            ("TodoWrite", ["todos": [Any]()], .running, "Updating todos", "할 일 업데이트 중"),
            ("mcp__github__create_issue", ["title": "Bug"], .completed, "Used github: create issue",
             "github: create issue 사용함"),
            ("mcp__claude_in_chrome__read_page", [:], .running, "Using claude in chrome: read page",
             "claude in chrome: read page 사용 중"),
            ("mcp__cfc3bc76-3f36-46d1-98e8-b71c77635d40__slack_read_channel", [:], .completed,
             "Used slack read channel", "slack read channel 사용함"),
            ("TaskOutput", ["task_id": "1"], .completed, "Used TaskOutput", "TaskOutput 사용함")
        ]
        for (name, input, phase, english, korean) in cases {
            let item = Self.claudeItem(name, input, phase: phase)
            guard case let .tool(tool) = item.kind else { XCTFail("\(name): \(item.kind)"); continue }
            XCTAssertEqual(ConversationLineWording.claudeTool(tool, phase: phase, localize: en)?.text, english, name)
            XCTAssertEqual(ConversationLineWording.claudeTool(tool, phase: phase, localize: ko)?.text, korean, name)
        }
    }

    func testClaudeShellCallsReadTheirDescription() {
        func words(_ input: [String: Any], _ phase: ConversationItemPhase, _ localize: @escaping ConversationLineWording.Localize)
            -> String {
            let item = Self.claudeItem("Bash", input, phase: phase)
            guard case let .command(command) = item.kind else { return "not a command: \(item.kind)" }
            return ConversationLineWording.command(command, phase: phase, harness: .claudeCode, localize: localize)
                .map(\.text).joined()
        }
        let described: [String: Any] = ["command": "swift test 2>&1 | tail -20", "description": "Run the tests"]
        XCTAssertEqual(words(described, .running, en), "Running the tests")
        XCTAssertEqual(words(described, .completed, en), "Ran the tests")
        XCTAssertEqual(words(described, .stopped, en), "Run the tests Stopped")
        XCTAssertEqual(words(described, .stopped, ko), "Run the tests 중지됨")
        XCTAssertEqual(words(described, .failed, en), "Failed to run the tests")
        XCTAssertEqual(words(described, .failed, ko), "Run the tests 실패")
        let noun: [String: Any] = ["command": "git status", "description": "Git status check"]
        XCTAssertEqual(words(noun, .completed, en), "Git status check")
        XCTAssertEqual(words(noun, .failed, en), "Failed to run Git status check")
        XCTAssertEqual(words(noun, .failed, ko), "실행 실패 Git status check")
        let bare: [String: Any] = ["command": "swift build\nswift test"]
        XCTAssertEqual(words(bare, .completed, en), "Ran swift build")
        XCTAssertEqual(words(bare, .completed, ko), "실행됨 swift build")
        XCTAssertEqual(words(bare, .running, en), "Running swift build")
        XCTAssertEqual(words(bare, .failed, en), "Failed to run swift build")
        XCTAssertEqual(words(bare, .stopped, en), "Ran swift build Stopped")
        let yaml: [String: Any] = ["command": "cat <<EOF\n\ndescription: not a field\nEOF"]
        XCTAssertEqual(words(yaml, .completed, en), "Ran cat <<EOF")
    }

    func testClaudeConjugatesTheVerbsItKnows() {
        let cases: [(String, String?, String?, String?)] = [
            ("Run the tests", "Running the tests", "Ran the tests", "run the tests"),
            ("Build and run tests", "Building and running tests", "Built and ran tests", "build and run tests"),
            ("Read the file then fix it", "Reading the file then fixing it", "Read the file then fixed it", nil),
            ("Commit and push", "Committing and pushing", "Committed and pushed", nil),
            ("Re-run the tests", "Re-running the tests", "Re-ran the tests", "re-run the tests"),
            ("Stop the server", "Stopping the server", "Stopped the server", nil),
            ("Copy files", "Copying files", "Copied files", nil),
            ("Check that the build works", "Checking that the build works", "Checked that the build works", nil),
            ("List files and output results", "Listing files and output results", "Listed files and output results", nil),
            ("Run tests and check it passes", "Running tests and check it passes", "Ran tests and check it passes", nil),
            ("  Install deps", "  Installing deps", "  Installed deps", nil),
            ("git status", nil, nil, nil),
            ("Ran tests", nil, nil, nil),
            ("RUN tests", nil, nil, nil),
            ("Review the fix", nil, nil, nil)
        ]
        for (description, running, done, infinitive) in cases {
            let forms = ClaudeDescriptionVerbs.forms(of: description)
            XCTAssertEqual(forms?.running, running, description)
            XCTAssertEqual(forms?.done, done, description)
            if let infinitive { XCTAssertEqual(forms?.infinitive, infinitive, description) }
        }
    }

    func testCodexSummaryNamesWhatWasDoneInItsOrder() {
        let work = [
            Self.codexCommand("c1", [.read(name: "a.swift", path: "/r/a.swift", command: "cat a.swift")]),
            Self.codexCommand("c2", [.search(query: "x", path: nil, command: "rg x")]),
            Self.fileChange("f1", ["/r/a.swift"]),
            Self.codexCommand("c3", [.unknown(command: "swift build")]),
            Self.codexCommand("c4", [.unknown(command: "swift test")])
        ]
        XCTAssertEqual(ConversationWorkSummary.title(for: work, harness: .codex, localize: en),
                       "Edited a file, read files, ran commands")
        XCTAssertEqual(ConversationWorkSummary.title(for: work, harness: .codex, localize: ko),
                       "파일 수정함, 파일을 읽음, 명령을 실행함")
        let reads = Array(work.prefix(2))
        XCTAssertEqual(ConversationWorkSummary.title(for: reads, harness: .codex, localize: en), "Read files")
        XCTAssertEqual(ConversationWorkSummary.title(for: reads, harness: .codex, localize: ko), "파일을 읽었습니다")
        XCTAssertEqual(ConversationWorkSummary.title(for: [work[3], Self.fileChange("f2", ["/r/a", "/r/b"])],
                                                     harness: .codex, localize: en),
                       "Edited files, ran a command")
        let tools = [Self.tool("m1", .mcp), Self.tool("w1", .webSearch), Self.tool("i1", .imageView)]
        XCTAssertEqual(ConversationWorkSummary.title(for: tools, harness: .codex, localize: en),
                       "Called a tool, searched the web")
        XCTAssertEqual(ConversationWorkSummary.title(for: tools, harness: .codex, localize: ko), "도구 호출함, 웹 검색함")
        XCTAssertEqual(ConversationWorkSummary.title(for: [Self.tool("i1", .imageView), Self.tool("i2", .sleep)],
                                                     harness: .codex, localize: ko), "작업함")
    }

    func testCodexGroupReadsItsRunningCommand() {
        let running = [
            Self.codexCommand("c1", [.read(name: "a.swift", path: nil, command: "cat a.swift")]),
            Self.codexCommand("c2", [.unknown(command: "swift test")], phase: .running)
        ]
        XCTAssertEqual(ConversationWorkSummary.header(for: running, harness: .codex, localize: en).text, "Running swift test")
        XCTAssertEqual(ConversationWorkSummary.header(for: running, harness: .codex, localize: ko).text, "swift test 실행 중")
        let reading = [running[1].with(phase: .completed),
                       Self.codexCommand("c3", [.read(name: "b.swift", path: nil, command: "cat b.swift")], phase: .running)]
        XCTAssertEqual(ConversationWorkSummary.header(for: reading, harness: .codex, localize: en).text, "Reading b.swift")
        let editing = [running[1].with(phase: .completed), Self.fileChange("f1", ["/r/a"], phase: .running)]
        XCTAssertEqual(ConversationWorkSummary.header(for: editing, harness: .codex, localize: ko).text, "파일 수정 중")
        XCTAssertEqual(ConversationWorkSummary.header(for: Array(reading.prefix(1)) + [running[0]], harness: .codex,
                                                      localize: en).text, "Read files, ran a command")
    }

    func testClaudeSummaryCountsEachKindMostFirst() {
        let work = [
            Self.claudeItem("Read", ["file_path": "/r/a.swift"], phase: .completed),
            Self.claudeItem("Read", ["file_path": "/r/a.swift"], phase: .completed),
            Self.claudeItem("Read", ["file_path": "/r/b.swift"], phase: .completed),
            Self.claudeItem("Bash", ["command": "swift build"], phase: .completed),
            Self.claudeItem("Bash", ["command": "swift test"], phase: .completed),
            Self.claudeItem("Bash", ["command": "git diff"], phase: .completed),
            Self.claudeItem("Grep", ["pattern": "TODO"], phase: .completed)
        ]
        XCTAssertEqual(ConversationWorkSummary.title(for: work, harness: .claudeCode, localize: en),
                       "Ran 3 commands, read 2 files, searched files")
        XCTAssertEqual(ConversationWorkSummary.title(for: work, harness: .claudeCode, localize: ko),
                       "명령 3개 실행함, 2개 파일 읽음, 파일 검색함")
        let more = work + [
            Self.claudeItem("Glob", ["pattern": "*.md"], phase: .completed),
            Self.claudeItem("mcp__github__create_issue", ["title": "x"], phase: .completed),
            Self.claudeItem("WebFetch", ["url": "https://example.com"], phase: .completed)
        ]
        XCTAssertEqual(ConversationWorkSummary.title(for: more, harness: .claudeCode, localize: en),
                       "Ran 3 commands, read 2 files, and 4 more tools")
        XCTAssertEqual(ConversationWorkSummary.title(for: more, harness: .claudeCode, localize: ko),
                       "명령 3개 실행함, 2개 파일 읽음 외 도구 4개 더")
        let edits = [Self.fileChange("e1", ["/r/a.swift"]), Self.fileChange("e2", ["/r/a.swift"]),
                     Self.claudeItem("Agent", ["prompt": "x", "subagent_type": "g"], phase: .completed),
                     Self.claudeItem("TodoWrite", ["todos": [Any]()], phase: .completed)]
        XCTAssertEqual(ConversationWorkSummary.title(for: edits, harness: .claudeCode, localize: en),
                       "Edited a file, ran an agent, updated the plan")
    }

    func testOtherHarnessesKeepTheirSummary() {
        let work = [
            Self.tool("t1", .activity("read")),
            Self.tool("t2", .activity("execute")),
            Self.tool("t3", .activity("read"))
        ]
        XCTAssertEqual(ConversationWorkSummary.title(for: work, harness: .openCode, localize: en),
                       "Read 2 files, used a tool")
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        XCTAssertEqual(ConversationWorkSummary.title(for: work, harness: .openCode, localize: en), "Used 3 tools",
                       "A harness that only reports tools does not claim how many files it read")
        XCTAssertEqual(ConversationWorkSummary.title(for: work + [Self.tool("c1", .activity("read"))],
                                                     harness: .cursorAgent, localize: en), "Used 4 tools")
        let stopped = ConversationTool(kind: .activity("execute"), name: "swift test")
        XCTAssertEqual(ConversationLineWording.tool(stopped, phase: .stopped, harness: .openCode, workspaceURL: nil,
                                                    localize: en).verb, "Stopped")
        NewDesign.isOn = false
        let command = ConversationCommand(command: "/bin/zsh -lc 'ls'", status: "completed")
        XCTAssertEqual(ConversationLineWording.command(command, phase: .completed, harness: .openCode, localize: en)
            .map(\.text), ["Ran /bin/zsh -lc 'ls'"])
        let titles = [("read", "Read `/repo/README.md`", "Read `/repo/README.md`"),
                      ("read", "Reading README.md", "Reading README.md"),
                      ("execute", "Execute `echo hi`", "Execute `echo hi`"),
                      ("edit", "Edit", "Edit"),
                      ("execute", "Executing: ls", "Executing: ls"),
                      ("search", "youtube", "search youtube"),
                      ("read", "Readme check", "read Readme check"),
                      ("search", "searchbar.tsx", "search searchbar.tsx")]
        for (kind, title, line) in titles {
            let tool = ConversationTool(kind: .activity(kind), name: title)
            XCTAssertEqual(ConversationLineWording.tool(tool, phase: .completed, harness: .grokBuild, workspaceURL: nil,
                                                        localize: en).text, line, title)
        }
    }

    func testTheRowsRender() throws {
        let folder = try WindowlessRender.directory("tool-wording-qa")
        let size = NSSize(width: 760, height: 980)
        try WindowlessRender.hostedInBothAppearances("rows", in: folder, size: size, passes: 10) { appearance in
            ToolWordingShowcase()
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(ParityTheme.canvas)
        }
    }

    static func claudeItem(_ name: String, _ input: [String: Any], phase: ConversationItemPhase) -> ConversationItem {
        let arguments = try! JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: input))
        let block: JSONValue = .object(["type": .string("tool_use"), "id": .string("toolu-\(name)-\(UUID().uuidString)"),
                                        "name": .string(name), "input": arguments])
        let frame: JSONValue = .object(["type": .string("assistant"),
                                        "message": .object(["content": .array([block])])])
        let started = ClaudeEventProjector().payloads(from: frame).compactMap { payload -> HarnessActivity? in
            if case let .activityStarted(activity) = payload { return activity }
            return nil
        }.first!
        return ConversationItem(
            id: started.id,
            kind: ConversationActivityProjection.kind(started, harness: .claudeCode, phase: phase, isApproved: false),
            phase: phase, source: .transcript(TranscriptEntry(content: .plan("")))
        )
    }

    static func codexCommand(_ id: String, _ actions: [ConversationCommandAction],
                             phase: ConversationItemPhase = .completed) -> ConversationItem {
        let script = actions.map { action in
            switch action {
            case let .read(_, _, command), let .listFiles(_, command), let .search(_, _, command),
                 let .unknown(command): command
            }
        }.joined(separator: " && ")
        let command = "/bin/zsh -lc \"" + script.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        return ConversationItem(id: id, kind: .command(ConversationCommand(command: command, status: "completed",
                                                                           actions: actions)),
                                phase: phase, source: .transcript(TranscriptEntry(content: .plan(""))))
    }

    static func fileChange(_ id: String, _ paths: [String], phase: ConversationItemPhase = .completed) -> ConversationItem {
        let rows = paths.map {
            ConversationFileChangeProjection.row(for: HarnessActivityDiff(path: $0, oldText: "a", newText: "b"),
                                                 phase: phase, workspaceURL: nil)
        }
        return ConversationItem(id: id, kind: .fileChange(ConversationFileChange(rows: rows, handoffs: [])), phase: phase,
                                source: .transcript(TranscriptEntry(content: .plan(""))))
    }

    static func tool(_ id: String, _ kind: ConversationTool.Kind) -> ConversationItem {
        ConversationItem(id: id, kind: .tool(ConversationTool(kind: kind, name: "")), phase: .completed,
                         source: .transcript(TranscriptEntry(content: .plan(""))))
    }

    func testAntigravityYardletMCPToolNamesStripHashPrefixAndMatchClaudeWording() throws {
        XCTAssertEqual(ConversationLineWording.mcpLabel("mcp_yardlet_e76971ce_browser_navigate"),
                       "yardlet: browser navigate")
        XCTAssertEqual(ConversationLineWording.mcpLabel("mcp_yardlet_read_task"),
                       "yardlet: read task")
        XCTAssertEqual(ConversationLineWording.mcpLabel("yardlet_e0c6a9e0_show_widget", allowsBareServerPrefix: true),
                       "yardlet: show widget")
        XCTAssertEqual(ConversationLineWording.mcpLabel("yardlet_spawn_task", allowsBareServerPrefix: true),
                       "yardlet: spawn task")
        XCTAssertNil(ConversationLineWording.mcpLabel("yardlet_spawn_task"))
        XCTAssertNil(ConversationLineWording.mcpLabel("mcp__yardlet___"))
        XCTAssertEqual(ConversationLineWording.mcpLabel("mcp__yardlet__foo_"), "yardlet: foo")
        XCTAssertNil(ConversationLineWording.mcpLabel("Read README.md"))
        XCTAssertNil(ConversationLineWording.mcpLabel("yardlet_config.json", allowsBareServerPrefix: true))
        XCTAssertNil(ConversationLineWording.mcpLabel("yardlet_docs/README.md", allowsBareServerPrefix: true))

        let nav = ConversationTool(kind: .activity("other"), name: "mcp_yardlet_e76971ce_browser_navigate")
        XCTAssertEqual(ConversationLineWording.tool(nav, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Used yardlet: browser navigate")
        XCTAssertEqual(ConversationLineWording.tool(nav, phase: .running, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Using yardlet: browser navigate")
        XCTAssertEqual(ConversationLineWording.tool(nav, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: ko).text,
                       "yardlet: browser navigate 사용함")
        XCTAssertEqual(ConversationLineWording.toolAccessibilityLabel(nav), "yardlet: browser navigate")

        let run = ConversationTool(kind: .activity("other"), name: "Run mcp_yardlet_f31bd028_list_tasks")
        XCTAssertEqual(ConversationLineWording.tool(run, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Used yardlet: list tasks")
        XCTAssertEqual(ConversationLineWording.toolAccessibilityLabel(run), "yardlet: list tasks")
        XCTAssertEqual(ConversationLineWording.mcpLabel("Run mcp_yardlet_read_task"), "yardlet: read task")
        XCTAssertEqual(ConversationLineWording.mcpLabel("Run mcp__github__create_issue"), "github: create issue")
        XCTAssertEqual(ConversationLineWording.mcpLabel("Run mcp_linear_create_issue"), "linear create issue")
        XCTAssertEqual(ConversationLineWording.mcpLabel("mcp_linear_create_issue"), "linear create issue")
        XCTAssertNil(ConversationLineWording.mcpLabel("Run the unit tests"))
        XCTAssertNil(ConversationLineWording.mcpLabel("Run mcp_tests.sh --all"))
        XCTAssertNil(ConversationLineWording.mcpLabel("Run mcp_server"), "no server and tool apart")
        XCTAssertNil(ConversationLineWording.mcpLabel("mcp_tests"))
        XCTAssertNil(ConversationLineWording.mcpLabel("mcp_---"))
        for (kind, title) in [("execute", "Run mcp_server"), ("read", "mcp_tests"), ("read", "mcp_my_tests")] {
            let call = ConversationTool(kind: .activity(kind), name: title)
            XCTAssertFalse(ConversationLineWording.tool(call, phase: .completed, harness: .antigravityCLI,
                                                        workspaceURL: nil, localize: en).text.hasPrefix("Used"), title)
        }
        var turn = ConversationTurn(id: "turn", status: .completed, timing: ConversationTurnTiming())
        turn.work = [ConversationItem(id: "run", kind: .tool(run), phase: .completed,
                                      source: .transcript(TranscriptEntry(content: .plan(""))))]
        let remoteTitle = RemoteConversationProjection.turn(turn, harness: .antigravityCLI, workspaceURL: nil)
            .items.first { $0.kind == .activity }?.title
        XCTAssertEqual(remoteTitle, ConversationLineWording.tool(run, phase: .completed, harness: .antigravityCLI,
                                                                 workspaceURL: nil).text)
        XCTAssertEqual(remoteTitle?.contains("yardlet: list tasks"), true)
        let line = #"{"type":"PLANNER_RESPONSE","step_index":3,"tool_calls":[{"name":"mcp_yardlet_f31bd028_list_tasks","args":{}}]}"#
        let restored = AntigravityTranscriptParser.entries(conversationID: "c", jsonl: Data(line.utf8)).compactMap {
            if case let .activity(activity, _) = $0.content { activity } else { nil }
        }
        let restoredTool = try XCTUnwrap(restored.first.map {
            ConversationTool(kind: .activity($0.kind), name: $0.title, input: $0.input)
        })
        XCTAssertEqual(ConversationLineWording.tool(restoredTool, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Used yardlet: list tasks")
        XCTAssertTrue(ConversationAgentRunProjection.isRunAgentCall(
            HarnessActivity(id: "c", kind: "other", title: "Run mcp_yardlet_f31bd028_run_agent")))
        XCTAssertTrue(AppModel.isSessionToolCall(
            HarnessActivity(id: "c", kind: "other", title: "Run mcp_yardlet_f31bd028_read_task"), named: "read_task"))
        XCTAssertFalse(AppModel.isSessionToolCall(
            HarnessActivity(id: "c", kind: "other", title: "Run mcp_yardlet_f31bd028_read_task"), named: "list_tasks"))

        let readFile = ConversationTool(kind: .activity("read"), name: "yardlet_config.json")
        XCTAssertEqual(ConversationLineWording.tool(readFile, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "read yardlet_config.json")
        let readDir = ConversationTool(kind: .activity("read"), name: "yardlet_tests")
        XCTAssertEqual(ConversationLineWording.tool(readDir, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "read yardlet_tests")
        let imageRow = ConversationTool(kind: .imageView, name: "yardlet_screenshot.png")
        XCTAssertEqual(ConversationLineWording.toolAccessibilityLabel(imageRow), "yardlet_screenshot.png")

        let regular = ConversationTool(kind: .activity("read"), name: "Read README.md")
        XCTAssertEqual(ConversationLineWording.tool(regular, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Read README.md")
    }

    func testUpdateStepsWordingAndSaysFailure() {
        let steps = ConversationTool(kind: .activity("other"), name: "Run update_steps")
        XCTAssertEqual(ConversationLineWording.tool(steps, phase: .running, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Updating todos")
        XCTAssertEqual(ConversationLineWording.tool(steps, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Updated todos")
        XCTAssertEqual(ConversationLineWording.tool(steps, phase: .failed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Failed to update todos")
        let bare = ConversationTool(kind: .activity("other"), name: "update_steps")
        XCTAssertEqual(ConversationLineWording.tool(bare, phase: .completed, harness: .antigravityCLI,
                                                    workspaceURL: nil, localize: en).text,
                       "Updated todos")

        XCTAssertTrue(ConversationLineWording.saysFailure(steps, phase: .failed, harness: .antigravityCLI))
        XCTAssertFalse(ConversationLineWording.saysFailure(steps, phase: .completed, harness: .antigravityCLI))

        for (kind, name) in [("read", "Read update_steps"), ("execute", "Execute rg update_steps"), ("edit", "Edit update_steps")] {
            let tool = ConversationTool(kind: .activity(kind), name: name)
            XCTAssertNotEqual(ConversationLineWording.tool(tool, phase: .completed, harness: .antigravityCLI,
                                                           workspaceURL: nil, localize: en).text,
                              "Updated todos", "\(name) must not read as 'Updated todos'")
            XCTAssertFalse(ConversationLineWording.saysFailure(tool, phase: .failed, harness: .antigravityCLI),
                           "\(name) must not say failure")
        }
    }
}

private extension ConversationItem {
    func with(phase: ConversationItemPhase) -> ConversationItem {
        var copy = self
        copy.phase = phase
        return copy
    }
}

private struct ToolWordingShowcase: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            section("Codex", harness: .codex, finished: Self.codexFinished, running: Self.codexRunning)
            section("Claude Code", harness: .claudeCode, finished: Self.claudeFinished, running: Self.claudeRunning)
        }
        .padding(24)
    }

    private func section(_ title: String, harness: HarnessKind, finished: [ConversationItem],
                         running: [ConversationItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            group(finished, harness: harness)
            group(running, harness: harness)
        }
    }

    private func group(_ items: [ConversationItem], harness: HarnessKind) -> some View {
        ConversationWorkGroup(items: items, harness: harness, startsOpen: true) { item in
            ConversationWorkLine(item: item, harness: harness, workspaceURL: URL(filePath: "/tmp/yardlet"),
                                 runInTerminal: { _ in })
        }
    }

    static var codexFinished: [ConversationItem] {
        [
            ToolRowWordingTests.codexCommand("c1", [
                .read(name: "Parser.swift", path: "/tmp/yardlet/Sources/Parser.swift", command: "sed -n '1,200p' Sources/Parser.swift"),
                .read(name: "Lexer.swift", path: "/tmp/yardlet/Sources/Lexer.swift", command: "sed -n '1,120p' Sources/Lexer.swift")
            ]),
            ToolRowWordingTests.codexCommand("c2", [.search(query: "parseArray", path: "Sources",
                                                            command: "rg -n parseArray Sources")]),
            ToolRowWordingTests.codexCommand("c3", [.listFiles(path: "Tests", command: "ls Tests")]),
            ToolRowWordingTests.fileChange("f1", ["/tmp/yardlet/Sources/Parser.swift"]),
            ConversationItem(id: "c4", kind: .command(ConversationCommand(
                command: "/bin/zsh -lc \"python3 - <<'PY'\nimport json\nprint(json.dumps({'ok': True}))\nPY\"",
                status: "completed", output: "{\"ok\": true}\n", exitCode: 0)),
                phase: .completed, source: .transcript(TranscriptEntry(content: .plan(""))))
        ]
    }

    static var codexRunning: [ConversationItem] {
        [
            ToolRowWordingTests.codexCommand("c5", [.search(query: "TODO", path: nil, command: "rg TODO")]),
            ToolRowWordingTests.codexCommand("c7", [.read(name: "Lexer.swift", path: "/tmp/yardlet/Sources/Lexer.swift",
                                                          command: "cat Sources/Lexer.swift")], phase: .running),
            ToolRowWordingTests.codexCommand("c6", [.unknown(command: "swift test --filter ParserTests")],
                                             phase: .running)
        ]
    }

    static var claudeFinished: [ConversationItem] {
        [
            ToolRowWordingTests.claudeItem("Read", ["file_path": "/tmp/yardlet/Sources/Parser.swift"], phase: .completed),
            ToolRowWordingTests.claudeItem("Grep", ["pattern": "parseArray", "path": "Sources"], phase: .completed),
            ToolRowWordingTests.claudeItem("Glob", ["pattern": "Tests/**/*.swift"], phase: .completed),
            ToolRowWordingTests.claudeItem("LS", ["path": "/tmp/yardlet/Sources"], phase: .completed),
            ToolRowWordingTests.claudeItem("WebFetch", ["url": "https://www.json.org/json-en.html", "prompt": "Grammar"],
                                           phase: .completed),
            ToolRowWordingTests.claudeItem("Bash", ["command": "swift test --filter ParserTests",
                                                    "description": "Run the parser tests"], phase: .completed),
            ToolRowWordingTests.claudeItem("mcp__github__create_issue", ["title": "Trailing commas"], phase: .completed)
        ]
    }

    static var claudeRunning: [ConversationItem] {
        [
            ToolRowWordingTests.claudeItem("TodoWrite", ["todos": [["content": "Fix", "status": "in_progress"]]],
                                           phase: .completed),
            ToolRowWordingTests.claudeItem("TodoWrite", ["todos": [["content": "Fix", "status": "in_progress"]]],
                                           phase: .failed),
            ToolRowWordingTests.claudeItem("Bash", ["command": "swift build", "description": "Build and run the app"],
                                           phase: .running)
        ]
    }
}

private extension NSView {
    func pressElements(labelled label: String) -> Int {
        WindowlessRender.withAccessibilityTree {
            var found: [AnyObject] = []
            func visit(_ node: AnyObject) {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label { found.append(child) }
                    visit(child)
                }
            }
            visit(self)
            return found.filter { $0.accessibilityPerformPress?() ?? false }.count
        }
    }
}
