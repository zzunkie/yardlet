import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WinSDK
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class WindowsConnectorProgramTests: XCTestCase {
    private struct Unreachable: ConnectorHTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.notConnectedToInternet) }
    }

    private final class SilentProgram: MCPStdioLaunching, MCPStdioChannel, @unchecked Sendable {
        let lines: AsyncStream<String>
        private let end: AsyncStream<String>.Continuation
        private let lock = NSLock()
        private var asked = false
        private var ended = false

        init() { (lines, end) = AsyncStream.makeStream(of: String.self) }

        var wasAsked: Bool { lock.withLock { asked } }
        var hasEnded: Bool { lock.withLock { ended } }

        func launch() throws -> any MCPStdioChannel { self }
        func send(_ message: Data) throws { lock.withLock { asked = true } }
        func errorTail() -> String { "" }

        func terminate() {
            lock.withLock { ended = true }
            end.finish()
        }
    }

    private final class ScriptedProgram: MCPStdioLaunching, @unchecked Sendable {
        final class Channel: MCPStdioChannel, @unchecked Sendable {
            let lines: AsyncStream<String>
            private let end: AsyncStream<String>.Continuation
            private let lock = NSLock()
            private var asked: [ToolJSON] = []
            private var ended = false
            private var answersNow: Bool
            private let holdsCalls: Bool

            init(answers: Bool, holdsCalls: Bool) {
                (lines, end) = AsyncStream.makeStream(of: String.self)
                (answersNow, self.holdsCalls) = (answers, holdsCalls)
            }

            var hasEnded: Bool { lock.withLock { ended } }
            var methods: [String] { lock.withLock { asked.compactMap { $0["method"]?.stringValue } } }

            func hang() { lock.withLock { answersNow = false } }

            func wakeUp() {
                let held = lock.withLock {
                    answersNow = true
                    return asked
                }
                held.forEach(answer)
            }

            func send(_ message: Data) throws {
                let message = try JSONDecoder().decode(ToolJSON.self, from: message)
                let answers = lock.withLock {
                    asked.append(message)
                    return answersNow
                }
                if answers { answer(message) }
            }

            private func answer(_ message: ToolJSON) {
                guard case .integer(let id) = message["id"],
                      !holdsCalls || message["method"]?.stringValue != "tools/call" else { return }
                end.yield(#"{"jsonrpc":"2.0","id":\#(id),"result":{"content":[]}}"#)
            }

            func errorTail() -> String { "" }

            func terminate() {
                lock.withLock { ended = true }
                end.finish()
            }
        }

        private let lock = NSLock()
        private var started: [Channel] = []
        private let firstAnswers: Bool
        private let firstHoldsCalls: Bool

        init(firstAnswers: Bool, firstHoldsCalls: Bool = false) {
            (self.firstAnswers, self.firstHoldsCalls) = (firstAnswers, firstHoldsCalls)
        }

        var channels: [Channel] { lock.withLock { started } }

        func launch() throws -> any MCPStdioChannel {
            lock.withLock {
                let isFirst = started.isEmpty
                let channel = Channel(answers: !isFirst || firstAnswers, holdsCalls: isFirst && firstHoldsCalls)
                started.append(channel)
                return channel
            }
        }
    }

    private func wait(until isTrue: () -> Bool) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(isTrue())
    }

    private static let npx = [
        ":: Created by npm, please don't edit manually.", "@ECHO OFF", "", "SETLOCAL", "",
        #"SET "NODE_EXE=%~dp0\node.exe""#, #"IF NOT EXIST "%NODE_EXE%" ("#, #"  SET "NODE_EXE=node""#, ")", "",
        #"SET "NPM_PREFIX_JS=%~dp0\node_modules\npm\bin\npm-prefix.js""#,
        #"SET "NPX_CLI_JS=%~dp0\node_modules\npm\bin\npx-cli.js""#,
        #"FOR /F "delims=" %%F IN ('CALL "%NODE_EXE%" "%NPM_PREFIX_JS%"') DO ("#,
        #"  SET "NPM_PREFIX_NPX_CLI_JS=%%F\node_modules\npm\bin\npx-cli.js""#, ")",
        #"IF EXIST "%NPM_PREFIX_NPX_CLI_JS%" ("#, #"  SET "NPX_CLI_JS=%NPM_PREFIX_NPX_CLI_JS%""#, ")", "",
        #""%NODE_EXE%" "%NPX_CLI_JS%" %*"#, ""
    ].joined(separator: "\r\n")

    private static let server = """
        const lines = require('readline').createInterface({ input: process.stdin })
        const answer = (id, result) => process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, result }) + '\\n')
        const names = ['SystemRoot', 'NOTES_TOKEN', 'YARDLET_TEST_SECRET', 'npm_config_cache']
        lines.on('line', line => {
          const { id, method, params } = JSON.parse(line)
          if (method === 'initialize') answer(id, { protocolVersion: params.protocolVersion, capabilities: {}, serverInfo: {} })
          if (method === 'tools/list') answer(id, { tools: [{ name: 'notes', inputSchema: { type: 'object' } }] })
          if (method === 'tools/call') answer(id, { content: [{ type: 'text', text: JSON.stringify({
            arguments: process.argv.slice(2), folder: process.cwd(), values: names.map(name => process.env[name] ?? '')
          }) }] })
        })
        """

    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "yardlet programs \(Foundation.UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func write(_ text: String, _ path: String) throws -> URL {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    func testNpmsOwnLauncherStartsNode() throws {
        let own = NPMCommandShim.Target(nodeArguments: [], script: ["node_modules", "npm", "bin", "npx-cli.js"],
                                        startsScriptItself: false)
        XCTAssertEqual(NPMCommandShim.parse(Self.npx), own)
        XCTAssertEqual(NPMCommandShim.parse(Self.npx.replacingOccurrences(of: "NPX_CLI", with: "NPM_CLI")
            .replacingOccurrences(of: "npx-cli", with: "npm-cli"))?.script.last, "npm-cli.js")
        XCTAssertNil(NPMCommandShim.parse(Self.npx.replacingOccurrences(of: "=%NPM_PREFIX_NPX_CLI_JS%", with: "=%OTHER%")))
        XCTAssertNil(NPMCommandShim.parse(Self.npx.replacingOccurrences(of: #""NODE_EXE=node""#, with: #""NODE_EXE=sh""#)))
        XCTAssertNil(NPMCommandShim.parse(#""%NODE_EXE%" "%NPX_CLI_JS%" %*"#))

        let shim = try write(Self.npx, "nodejs/npx.cmd")
        let node = try write("", "nodejs/node.exe")
        let script = try write("", "nodejs/node_modules/npm/bin/npx-cli.js")
        let launch = try XCTUnwrap(NPMCommandShim.launch(shim, arguments: ["-y", "@example/notes-mcp"], searchPath: ""))
        XCTAssertEqual(launch.executable.nativePath, node.nativePath)
        XCTAssertEqual(launch.arguments, [script.nativePath, "-y", "@example/notes-mcp"])
    }

    func testProgramsAreFoundWithTheirWindowsEndings() throws {
        let shim = try write(Self.npx, ".local/bin/yardlet-test-npx.cmd")
        let program = try write("", ".local/bin/yardlet-test-uvx.exe")
        try write("", ".local/bin/yardlet-test-words.txt")
        let locate = { (name: String) in ConnectorPrograms.locate(name, home: self.root)?.nativePath }
        XCTAssertEqual(locate("yardlet-test-npx"), shim.nativePath)
        XCTAssertEqual(locate("yardlet-test-uvx"), program.nativePath)
        XCTAssertEqual(locate(#"~\.local\bin\yardlet-test-uvx"#), program.nativePath)
        XCTAssertEqual(locate("~/.local/bin/yardlet-test-npx.cmd"), shim.nativePath)
        XCTAssertEqual(locate(shim.nativePath), shim.nativePath)
        XCTAssertNil(locate("yardlet-test-words"))
        XCTAssertNil(locate(#".local\bin\yardlet-test-uvx"#))
        XCTAssertNil(locate(""))
    }

    func testAProgramGetsWindowsOwnValuesAndNothingElse() {
        let executable = URL(filePath: #"C:\Program Files\nodejs\npx.cmd"#)
        let folder = URL(filePath: #"C:\Users\person\AppData\Local\Yardlet\ConnectorPrograms\one"#, directoryHint: .isDirectory)
        let base = ["SYSTEMROOT": #"C:\Windows"#, "ComSpec": #"C:\Windows\system32\cmd.exe"#, "PATHEXT": ".COM;.EXE;.CMD",
                    "TEMP": #"C:\Users\person\AppData\Local\Temp"#, "USERPROFILE": #"C:\Users\person"#,
                    "APPDATA": #"C:\Users\person\AppData\Roaming"#, "ProgramFiles(x86)": #"C:\Program Files (x86)"#,
                    "PATH": #"C:\Windows\system32;C:\tools"#, "GITHUB_TOKEN": "not for this program"]
        let values = ConnectorPrograms.environment(executable: executable, folder: folder,
                                                   values: ["NOTES_TOKEN": "given", "uv_cache_dir": #"D:\cache"#], base: base,
                                                   home: URL(filePath: #"C:\Users\person"#))
        XCTAssertEqual(values["SystemRoot"], #"C:\Windows"#)
        XCTAssertEqual(values["ComSpec"], #"C:\Windows\system32\cmd.exe"#)
        XCTAssertEqual(values["USERPROFILE"], #"C:\Users\person"#)
        XCTAssertEqual(values["ProgramFiles(x86)"], #"C:\Program Files (x86)"#)
        XCTAssertEqual(values["NOTES_TOKEN"], "given")
        XCTAssertNil(values["GITHUB_TOKEN"])
        XCTAssertNil(values["HOME"])
        XCTAssertEqual(values["npm_config_cache"], #"C:\Users\person\AppData\Local\Yardlet\ConnectorPrograms\one\npm"#)
        XCTAssertNil(values["UV_CACHE_DIR"])
        XCTAssertEqual(values["uv_cache_dir"], #"D:\cache"#)
        let folders = (values["Path"] ?? "").split(separator: ";").map(String.init)
        XCTAssertEqual(folders.first, #"C:\Program Files\nodejs"#)
        XCTAssertTrue(folders.contains(#"C:\Windows\system32"#))
        XCTAssertTrue(folders.contains(#"C:\tools"#))
    }

    func testAServerStartedThroughTheCommandPromptIsKnownByItsProgram() throws {
        let entry = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
            {"command": "cmd", "args": ["/c", "npx", "-y", "@example/notes-mcp@1.2.0"], "env": {"NOTES_TOKEN": "fake"}}
            """#.utf8))
        let server = try XCTUnwrap(NativeMCPConfigFiles.server(named: "Notes", entry: entry, scope: .claudeUser))
        XCTAssertEqual(server.command, "npx")
        XCTAssertEqual(server.programKey, "npx|@example/notes-mcp")
        let launch = try XCTUnwrap(NativeMCPLaunch.from(entry))
        XCTAssertEqual(launch.command, "npx")
        XCTAssertEqual(launch.arguments, ["-y", "@example/notes-mcp@1.2.0"])
        let draft = ConnectorProgramDraft.imported(name: "Notes", place: "Cursor", launch: launch)
        XCTAssertEqual(draft.runtime, .npx)
        XCTAssertEqual(draft.commandLine(draft.initialValues), "npx -y @example/notes-mcp@1.2.0")

        let codex = """
            [mcp_servers.notes]
            command = "C:\\\\Windows\\\\System32\\\\cmd.exe"
            args = ["/d", "/s", "/c", "npx.cmd", "-y", "@example/notes-mcp"]
            """
        XCTAssertEqual(CodexNativeMCPConfig.parse(codex).servers.first?.programKey, "npx|@example/notes-mcp")
        XCTAssertEqual(CodexNativeMCPConfig.launch(codex, server: "notes")?.command, "npx.cmd")

        let lookup = ExecutableLookup.current
        XCTAssertEqual(lookup.withoutCommandPrompt("cmd", ["/k", "npx"]).command, "cmd")
        XCTAssertEqual(lookup.withoutCommandPrompt("cmd", ["/c", #"%APPDATA%\npm\tool.cmd"#]).command, "cmd")
        XCTAssertEqual(lookup.withoutCommandPrompt("cmd", ["/c", "npx one"]).command, "cmd")
        XCTAssertEqual(ConnectorPrograms.key(program: #"C:\Program Files\nodejs\npx.cmd"#, package: "one-mcp"), "npx|one-mcp")
        XCTAssertEqual(ConnectorPrograms.commandLine("npx", [#"C:\notes\of mine"#, "", "secret-value"], hiding: ["secret-value"]),
                       #"npx "C:\notes\of mine" "" •••"#)
    }

    func testTheServersOfAFolderAreFoundHoweverClaudeCodeWroteThePath() throws {
        let work = root.appending(path: "Work", directoryHint: .isDirectory)
        let native = work.nativePath
        for (index, path) in [native, native.replacingOccurrences(of: #"\"#, with: "/"), native.uppercased()].enumerated() {
            let settings: [String: Any] = ["projects": [path: [
                "mcpServers": ["Notes": ["command": "npx", "args": ["-y", "@example/notes-mcp"]], "Off": ["command": "off-mcp"]],
                "disabledMcpServers": ["Off"]
            ]]]
            let file = try write(String(decoding: try JSONSerialization.data(withJSONObject: settings), as: UTF8.self),
                                 "account \(index)/.claude.json")
            func loaded(in folder: URL) -> [String] {
                NativeMCPInventory.loadedServers(harness: .claudeCode, configFolder: file.deletingLastPathComponent(),
                                                 workspaceURL: folder, homeURL: root).map(\.name)
            }
            XCTAssertEqual(loaded(in: work), ["Notes"], path)
            XCTAssertEqual(loaded(in: root.appending(path: "Other", directoryHint: .isDirectory)), [], path)
        }
    }

    func testAProgramThatNeverAnswersIsGivenUpOrCancelled() async throws {
        let folders = root.appending(path: "programs", directoryHint: .isDirectory)
        for cancels in [false, true] {
            let silent = SilentProgram()
            var environment = ConnectorCenter.Environment(
                repository: InMemoryConnectorRepository(), credentials: InMemoryConnectorCredentialStore(), http: Unreachable(),
                userAgent: nil, sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1")
            environment.programFolders = folders
            environment.locateProgram = { URL(filePath: #"C:\tools\"# + $0 + ".exe") }
            environment.programLauncher = { _ in silent }
            environment.programStartTimeout = cancels ? .seconds(600) : .seconds(2)
            let center = ConnectorCenter(environment: environment)
            let launch = NativeMCPLaunch(command: "npx", arguments: ["-y", "@example/notes-mcp"], environment: [:])
            let draft = ConnectorProgramDraft.imported(name: "Notes", place: "Cursor", launch: launch)
            let (program, spec) = draft.plan(draft.initialValues)
            let record = try await center.addProgram(name: draft.name, program: program, spec: spec)
            for _ in 0..<1_500 where !silent.wasAsked { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(silent.wasAsked)
            if cancels { center.cancelConnect(record.id) }
            for _ in 0..<1_500 where center.isConnecting(record.id) || !silent.hasEnded {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(center.isConnecting(record.id))
            XCTAssertTrue(silent.hasEnded)
            XCTAssertEqual(center.failures[record.id],
                           cancels ? nil : L10n.string("The program didn't answer within 3 minutes."))
        }
    }

    func testAStartNobodyWaitsForIsGivenUpAndTheNextCallStartsAnew() async throws {
        let program = ScriptedProgram(firstAnswers: false)
        let client = MCPStdioClient(launcher: program, clientVersion: "1")
        let calls = (0..<2).map { _ in Task { try await client.callTool(name: "notes", arguments: .object([:])) } }
        try await wait { program.channels.first?.methods == ["initialize"] }
        try await Task.sleep(for: .milliseconds(200))
        calls[0].cancel()
        if case .success = await calls[0].result { XCTFail("the program never answered") }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(program.channels.first?.hasEnded, false, "another call still waits")
        calls[1].cancel()
        if case .success = await calls[1].result { XCTFail("the program never answered") }
        try await wait { program.channels.first?.hasEnded == true }
        _ = try await client.callTool(name: "notes", arguments: .object([:]))
        XCTAssertEqual(program.channels.count, 2)
        XCTAssertEqual(program.channels.last?.hasEnded, false)
    }

    func testACallCancelledAtOnceLeavesNoProgramRunning() async throws {
        for turn in 0..<50 {
            let answers = turn.isMultiple(of: 2), program = ScriptedProgram(firstAnswers: answers)
            let client = MCPStdioClient(launcher: program, clientVersion: "1")
            let call = Task { try await client.callTool(name: "notes", arguments: .object([:])) }
            call.cancel()
            _ = await call.result
            let isReady = await client.initialized
            XCTAssertFalse(isReady && !answers)
            if !isReady { XCTAssertTrue(program.channels.allSatisfy(\.hasEnded)) }
        }
    }

    func testASlowStartServesTheCallThatStillWaits() async throws {
        let program = ScriptedProgram(firstAnswers: false)
        let client = MCPStdioClient(launcher: program, clientVersion: "1")
        let calls = (0..<2).map { _ in Task { try await client.callTool(name: "notes", arguments: .object([:])) } }
        try await wait { program.channels.first?.methods == ["initialize"] }
        try await Task.sleep(for: .milliseconds(200))
        calls[0].cancel()
        _ = await calls[0].result
        program.channels.first?.wakeUp()
        _ = try await calls[1].value
        XCTAssertEqual(program.channels.count, 1)
    }

    func testAProgramThatHangsLaterIsReplacedAtTheNextCall() async throws {
        let program = ScriptedProgram(firstAnswers: true)
        let client = MCPStdioClient(launcher: program, clientVersion: "1", pingLimit: .milliseconds(200))
        _ = try await client.callTool(name: "notes", arguments: .object([:]))
        program.channels.first?.hang()
        let call = Task { try await client.callTool(name: "notes", arguments: .object([:])) }
        try await wait { program.channels.first?.methods.filter { $0 == "tools/call" }.count == 2 }
        call.cancel()
        _ = await call.result
        XCTAssertEqual(program.channels.first?.hasEnded, false, "it may still be at work")
        _ = try await client.callTool(name: "notes", arguments: .object([:]))
        XCTAssertEqual(program.channels.first?.hasEnded, true)
        XCTAssertEqual(program.channels.count, 2)
    }

    func testAProgramThatIsOnlyBusyWithACallIsKept() async throws {
        let program = ScriptedProgram(firstAnswers: true, firstHoldsCalls: true)
        let client = MCPStdioClient(launcher: program, clientVersion: "1", pingLimit: .seconds(10))
        let call = Task { try await client.callTool(name: "notes", arguments: .object([:])) }
        try await wait { program.channels.first?.methods.contains("tools/call") == true }
        call.cancel()
        _ = await call.result
        _ = try await client.listTools()
        XCTAssertEqual(program.channels.first?.methods.contains("ping"), true)
        XCTAssertEqual(program.channels.count, 1)
    }

    func testACallSaysThatTheProgramNeverStarted() async throws {
        let silent = SilentProgram(), repository = InMemoryConnectorRepository()
        var environment = ConnectorCenter.Environment(
            repository: repository, credentials: InMemoryConnectorCredentialStore(), http: Unreachable(),
            userAgent: nil, sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1")
        environment.programFolders = root.appending(path: "programs", directoryHint: .isDirectory)
        environment.locateProgram = { URL(filePath: #"C:\tools\"# + $0 + ".exe") }
        environment.programLauncher = { _ in silent }
        environment.toolCallLimit = .milliseconds(500)
        let tool = ToolJSON.object(["name": .string("notes"), "inputSchema": .object(["type": .string("object")])])
        let launch = NativeMCPLaunch(command: "npx", arguments: ["-y", "@example/notes-mcp"], environment: [:])
        let draft = ConnectorProgramDraft.imported(name: "Notes", place: "Cursor", launch: launch)
        let (plan, spec) = draft.plan(draft.initialValues)
        let record = ConnectorRecord(name: "Notes", slug: "notes", serverURL: try XCTUnwrap(URL(string: "yardlet-program:notes")),
                                     authorization: .none, status: .connected, tools: [tool], program: plan)
        try environment.credentials.bound(to: record.credentialDestination).save(.program(spec), for: record.id)
        repository.records = [record]
        let center = ConnectorCenter(environment: environment)
        let answer = await center.callConnectorTool(named: "notes_notes", arguments: .object([:]), for: ConnectorToolContext())
        XCTAssertEqual(answer?.isError, true)
        XCTAssertTrue(answer?.text.contains("(npx) to start") == true, answer?.text ?? "")
        try await wait { silent.hasEnded }
    }

    func testAProgramsFolderThatCouldNotGoIsRemovedAtALaterStart() async throws {
        try write("open", "programs/removed one/npm/held.txt")
        try write("kept", "programs/kept/npm/notes.txt")
        let folders = try XCTUnwrap(root).appending(path: "programs", directoryHint: .isDirectory)
        let folder = folders.appending(path: "removed one", directoryHint: .isDirectory)
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folders.nativePath).sorted() }

        let held = folder.appending(path: "npm/held.txt").nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        XCTAssertNotEqual(held, INVALID_HANDLE_VALUE)
        await ConnectorPrograms.removeFolder(folder, attempts: 2, wait: .milliseconds(10))
        await ConnectorPrograms.removeLeftFolders(in: folders)
        XCTAssertEqual(try names(), ["kept", "removed one", "removed one.removed"])

        CloseHandle(held)
        await ConnectorPrograms.removeLeftFolders(in: folders)
        XCTAssertEqual(try names(), ["kept"])
    }

    func testAConnectedProgramWithoutAPackageIsNotOfferedAgain() throws {
        func server(_ name: String, _ script: String) throws -> NativeMCPServer {
            let entry = JSONValue.object(["command": .string(#"C:\Program Files\nodejs\node.exe"#),
                                          "args": .array([.string(script)])])
            return try XCTUnwrap(NativeMCPConfigFiles.server(named: name, entry: entry, scope: .claudeUser))
        }
        let home = NativeMCPHome(kind: .claude(file: root.appending(path: "one.json")), account: nil)
        let inventory = [NativeMCPInventoryEntry(home: home, servers: [
            try server("notes", "notes.mjs"), try server("files", "files.mjs")
        ], accountConnectors: [])]
        XCTAssertEqual(ConnectorImportSuggestion.suggestions(from: inventory, connected: []).map(\.name).sorted(),
                       ["files", "notes"])

        let launch = NativeMCPLaunch(command: #"C:\Program Files\nodejs\node.exe"#, arguments: ["notes.mjs"], environment: [:])
        let draft = ConnectorProgramDraft.imported(name: "notes", place: "Claude Code", launch: launch)
        let program = draft.plan(draft.initialValues).program
        XCTAssertNil(program.key)
        let id = Foundation.UUID()
        let record = ConnectorRecord(id: id, name: draft.name, slug: "notes",
                                     serverURL: try XCTUnwrap(URL(string: "yardlet-program:\(id.uuidString)")),
                                     authorization: .none, program: program)
        XCTAssertEqual(ConnectorImportSuggestion.suggestions(from: inventory, connected: [record]).map(\.name), ["files"])
    }

    func testAProgramConnectsAndItsToolsAreCalled() async throws {
        guard let node = ConnectorPrograms.locate("node", home: FileManager.default.homeDirectoryForCurrentUser),
              node.pathExtension.lowercased() == "exe" else { throw XCTSkip("Node.js isn't on this PC") }
        try write(Self.npx, "bin/npx.cmd")
        try write(Self.server, "bin/node_modules/npm/bin/npx-cli.js")
        let home = try XCTUnwrap(root)
        var environment = ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(), credentials: InMemoryConnectorCredentialStore(), http: Unreachable(),
            userAgent: nil, sha256: WindowsOAuthUserAgent.sha256, clientVersion: "1")
        environment.programFolders = home.appending(path: "programs", directoryHint: .isDirectory)
        environment.locateProgram = { ConnectorPrograms.locate(home.appending(path: "bin/\($0)").nativePath, home: home) }
        let center = ConnectorCenter(environment: environment)
        let launch = NativeMCPLaunch(command: "npx", arguments: ["-y", "@example/notes-mcp", #"a "b" c\"#],
                                     environment: ["NOTES_TOKEN": "fake-notes-token"])
        let draft = ConnectorProgramDraft.imported(name: "Notes", place: "Cursor", launch: launch)
        let (program, spec) = draft.plan(draft.initialValues)
        let record = try await center.addProgram(name: draft.name, program: program, spec: spec)
        await center.waitForConnection(record.id)
        XCTAssertEqual(center.record(record.id)?.status, .connected, center.failures[record.id] ?? "")
        XCTAssertEqual(center.record(record.id)?.tools.count, 1)

        let folder = environment.programFolders.appending(path: record.id.uuidString, directoryHint: .isDirectory)
        let executable = try XCTUnwrap(environment.locateProgram("npx"))
        let base = RuntimeProcessEnvironment.app.merging(["YARDLET_TEST_SECRET": "not for this program"]) { _, new in new }
        let client = MCPStdioClient(launcher: ProcessMCPStdioLauncher(
            executable: executable, arguments: spec.arguments,
            environment: ConnectorPrograms.environment(executable: executable, folder: folder, values: spec.environment,
                                                       base: base, home: home),
            directory: folder), clientVersion: "1")
        let result = try await client.callTool(name: "notes", arguments: .object([:]))
        let text = try XCTUnwrap(result["content"]?.arrayValue?.first?["text"]?.stringValue)
        let seen = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        XCTAssertEqual(seen["arguments"]?.arrayValue?.compactMap(\.stringValue), spec.arguments)
        XCTAssertEqual(seen["folder"]?.stringValue?.lowercased(), folder.nativePath.lowercased())
        let values = seen["values"]?.arrayValue?.compactMap(\.stringValue) ?? []
        XCTAssertEqual(values.count, 4)
        XCTAssertFalse(values.first?.isEmpty ?? true)
        XCTAssertEqual(values.dropFirst().prefix(2), ["fake-notes-token", ""])
        XCTAssertEqual(values.last, folder.appending(path: "npm").nativePath)
        await client.close()
        center.remove(record.id)
        for _ in 0..<150 where FileManager.default.fileExists(atPath: folder.nativePath) {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.nativePath))
    }
}
