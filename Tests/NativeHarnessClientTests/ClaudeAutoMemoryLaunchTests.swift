import Foundation
import XCTest
@testable import NativeHarnessClient
import YardletAgentTools

final class ClaudeAutoMemoryLaunchTests: XCTestCase {
    static let memoryVariables = [
        "CLAUDE_CODE_DISABLE_AUTO_MEMORY", "CLAUDE_CODE_SIMPLE",
        "CLAUDE_CODE_POST_TURN_MEMORY", "CLAUDE_CODE_POST_TURN_MEMORY_CONFIG", "CLAUDE_CODE_POST_TURN_MEMORY_SYNC",
        "CLAUDE_CODE_REMOTE_MEMORY_DIR", "CLAUDE_MEMORY_STORES",
        "CLAUDE_COWORK_MEMORY_PATH_OVERRIDE", "CLAUDE_COWORK_MEMORY_GUIDELINES",
        "CLAUDE_COWORK_MEMORY_EXTRA_GUIDELINES", "CLAUDE_COWORK_MEMORY_INDEX_CONTENT"
    ]

    func testYardletAddsNoMemoryVariableOfItsOwn() {
        for claudeAIConnectors in [false, true] {
            let environment = ClaudeProcessTransport.environment(
                base: [:], overrides: ["CLAUDE_CONFIG_DIR": "/tmp/claude-account"],
                claudeAIConnectors: claudeAIConnectors
            )
            for name in Self.memoryVariables {
                XCTAssertNil(environment[name], "\(name) is the CLI's to read, not Yardlet's to set")
            }
            XCTAssertEqual(environment["CLAUDE_CODE_ENTRYPOINT"], "native-harness-client")
        }
    }

    func testThePersonsOwnMemorySwitchReachesTheCLIUnchanged() {
        let fromShell = ClaudeProcessTransport.environment(
            base: ["CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"], overrides: [:]
        )
        XCTAssertEqual(fromShell["CLAUDE_CODE_DISABLE_AUTO_MEMORY"], "1")
        let fromAccount = ClaudeProcessTransport.environment(
            base: [:], overrides: ["CLAUDE_CODE_DISABLE_AUTO_MEMORY": "0"]
        )
        XCTAssertEqual(fromAccount["CLAUDE_CODE_DISABLE_AUTO_MEMORY"], "0")
    }

    func testAStartedTaskGivesTheCLINothingAboutMemory() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-claude-launch-\(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let record = root.appending(path: "launch.txt")
        let executable = try Self.standIn(recordingTo: record, in: root)
        let configDirectory = root.appending(path: "config", directoryHint: .isDirectory)
        let privateDirectory = root.appending(path: "private", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: privateDirectory, withIntermediateDirectories: true)

        let adapter = ClaudeAdapter(
            executableURL: executable,
            environmentOverrides: ["CLAUDE_CONFIG_DIR": configDirectory.path(percentEncoded: false)],
            asksForNextMessageSuggestions: { false }
        )
        let localID = UUID()
        await adapter.setAgentToolServer(AgentToolServerLaunch(
            command: "/usr/bin/true", environment: [:], privateDirectory: privateDirectory,
            leftOutServerURLs: [try XCTUnwrap(URL(string: "https://mcp.linear.app/mcp"))]
        ), for: localID)
        let instructions = "Answer in Korean."
        await adapter.setYardletInstructions(YardletInstructionsDelivery(text: instructions), for: localID)
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: localID, workspaceURL: root, initialPrompt: nil
        ))
        let lines = try String(contentsOf: record, encoding: .utf8).split(separator: "\n").map(String.init)
        await adapter.close(handle)

        let arguments = lines.filter { $0.hasPrefix("ARG\t") }.map { String($0.dropFirst(4)) }
        var environment: [String: String] = [:]
        for line in lines where line.hasPrefix("ENV\t") {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            environment[String(fields[1])] = fields.count > 2 ? String(fields[2]) : ""
        }

        XCTAssertTrue(arguments.contains("--print"))
        XCTAssertEqual(arguments.firstIndex(of: "--input-format").map { arguments[$0 + 1] }, "stream-json")
        XCTAssertFalse(arguments.contains("--bare"))
        XCTAssertFalse(arguments.contains("--safe-mode"))
        XCTAssertFalse(
            arguments.contains { $0.lowercased().contains("memory") },
            "No launch argument concerns memory"
        )
        let settingsText = try XCTUnwrap(arguments.firstIndex(of: "--settings").map { arguments[$0 + 1] })
        let settings = try JSONSerialization.jsonObject(with: Data(settingsText.utf8)) as? [String: Any]
        XCTAssertEqual(settings.map { Set($0.keys) }, ["deniedMcpServers"])
        XCTAssertEqual(arguments.filter { $0.hasPrefix("--append-system-prompt") },
                       ["--append-system-prompt=\(instructions)"])

        XCTAssertEqual(environment["CLAUDE_CODE_ENTRYPOINT"], "native-harness-client")
        XCTAssertEqual(environment["CLAUDE_CONFIG_DIR"], configDirectory.path(percentEncoded: false))
        let inherited = ProcessInfo.processInfo.environment
        for name in Self.memoryVariables {
            XCTAssertEqual(environment[name], inherited[name], "\(name) passes through as Yardlet received it")
        }
    }

    func testCleanLaunchUsesTheSameAccountAndPermissionThroughTheProductAdapter() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "clean-agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let record = root.appending(path: "launch.txt")
        let executable = try Self.standIn(recordingTo: record, in: root)
        let account = root.appending(path: "selected-account").path(percentEncoded: false)
        let wrapped = YHPProviderCompatibilityAdapter(adapter: ClaudeAdapter(executableURL: executable,
            environmentOverrides: ["CLAUDE_CONFIG_DIR": account, "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "0"]),
            manifest: HarnessProtocolCompatibilityManifest.claude())

        for clean in [true, false] {
            let id = UUID()
            if clean {
                let prepared = await wrapped.prepareCleanLaunch(for: id)
                XCTAssertTrue(prepared)
            }
            await wrapped.setYardletInstructions(.init(text: "Personal guidance"), for: id)
            await wrapped.setLaunchOptions([ClaudeLaunchOption.permissionMode: ClaudePermissionMode.plan], for: id)
            let handle = try await wrapped.createSession(.init(localSessionID: id, workspaceURL: root, initialPrompt: nil))
            let lines = try String(contentsOf: record, encoding: .utf8).components(separatedBy: "\n")
            await wrapped.close(handle)
            let args = lines.filter { $0.hasPrefix("ARG\t") }.map { String($0.dropFirst(4)) }
            for flag in ["--safe-mode", "--disable-slash-commands", "--strict-mcp-config"] {
                XCTAssertEqual(args.contains(flag), clean, flag)
            }
            XCTAssertEqual(args.contains("--append-system-prompt=Personal guidance"), !clean)
            XCTAssertFalse(args.contains("--bare"))
            XCTAssertEqual(args.firstIndex(of: "--permission-mode").map { args[$0 + 1] }, "plan")
            XCTAssertTrue(lines.contains("ENV\tCLAUDE_CONFIG_DIR\t\(account)"))
            XCTAssertTrue(lines.contains("ENV\tCLAUDE_CODE_DISABLE_AUTO_MEMORY\t\(clean ? "1" : "0")"))
        }
    }

    func testOnlyABotSessionTurnsOffMemoryConnectorsAndShell() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bot-launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let record = root.appending(path: "launch.txt")
        let adapter = ClaudeAdapter(executableURL: try Self.standIn(recordingTo: record, in: root),
                                    asksForNextMessageSuggestions: { false })
        let inherited = ProcessInfo.processInfo.environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"]
        for isBot in [true, false] {
            let id = UUID()
            if isBot {
                let accepted = await adapter.setBotSessionPolicy(
                    HarnessBotSessionPolicy(turnsOffMemory: true, turnsOffConnectors: true, blocksShellAndWeb: true), for: id)
                XCTAssertTrue(accepted)
            }
            let handle = try await adapter.createSession(.init(localSessionID: id, workspaceURL: root, initialPrompt: nil))
            let lines = try String(contentsOf: record, encoding: .utf8).components(separatedBy: "\n")
            await adapter.close(handle)
            let args = lines.filter { $0.hasPrefix("ARG\t") }.map { String($0.dropFirst(4)) }
            XCTAssertEqual(args.contains("--strict-mcp-config"), isBot)
            let blocked = args.firstIndex(of: "--disallowedTools").map {
                Array(args[($0 + 1)...].prefix(HarnessBotLaunch.blockedClaudeTools.count))
            }
            XCTAssertEqual(blocked, isBot ? HarnessBotLaunch.blockedClaudeTools : nil)
            XCTAssertEqual(args.contains("--restricted"), isBot)
            XCTAssertEqual(args.contains("--allow-dangerously-skip-permissions"), !isBot)
            let memory = lines.first { $0.hasPrefix("ENV\tCLAUDE_CODE_DISABLE_AUTO_MEMORY\t") }.map { String($0.split(separator: "\t").last ?? "") }
            XCTAssertEqual(memory, isBot ? "1" : inherited)
            if isBot {
                XCTAssertTrue(lines.contains("ENV\t\(ClaudeAIConnectorPreference.environmentVariable)\tfalse"))
            }
        }
        let policy = HarnessBotSessionPolicy(turnsOffMemory: true, turnsOffConnectors: true, blocksShellAndWeb: true)
        for (named, isBot) in [(["bot_memory"], true), ([], true), (["bot_memory"], false)] {
            var configuration = ClaudeLaunchConfiguration(providerSessionID: "s", workspaceURL: root, resumesExistingSession: false)
            configuration.agentToolConfigPath = "/tmp/mcp.json"
            configuration.additionalClaudeAllowedToolNames = named
            configuration.botPolicy = isBot ? policy : nil
            let args = ClaudeProcessTransport.arguments(for: configuration)
            let allowed = args.firstIndex(of: "--allowedTools").map { Array(args[($0 + 1)...].prefix { !$0.hasPrefix("--") }) }
            let expected = named.map { "mcp__\(AgentToolEnvironment.serverName)__\($0)" }
            XCTAssertEqual(allowed, isBot ? (expected.isEmpty ? nil : expected)
                                          : AgentToolServerLaunch.claudeAllowedTools + expected)
        }
    }

    private static func standIn(recordingTo record: URL, in folder: URL) throws -> URL {
        let names = (["CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CONFIG_DIR", ClaudeAIConnectorPreference.environmentVariable]
            + memoryVariables).joined(separator: " ")
        let path = record.path(percentEncoded: false)
        let script = """
        #!/bin/sh
        record='\(path)'
        for argument in "$@"; do printf 'ARG\\t%s\\n' "$argument"; done > "$record.part"
        for name in \(names); do
          eval "present=\\${$name+set}"
          if [ "$present" = set ]; then eval "value=\\$$name"; printf 'ENV\\t%s\\t%s\\n' "$name" "$value"; fi
        done >> "$record.part"
        mv "$record.part" "$record"
        while IFS= read -r line; do
          id=$(printf '%s\\n' "$line" | sed -n 's/.*"request_id" *: *"\\([^"]*\\)".*/\\1/p')
          if [ -n "$id" ]; then
            printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{}}}\\n' "$id"
          fi
        done
        """
        let executable = folder.appending(path: "claude")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path(percentEncoded: false))
        return executable
    }
}
