import Foundation
@testable import NativeHarnessClient
import XCTest

final class HarnessBotProcessFenceTests: XCTestCase {
    func testAntigravityRefusesEveryToolButItsFileToolsAndTheBotsServer() throws {
        let home = URL(filePath: "/bots/home", directoryHint: .isDirectory)
        let plan = try XCTUnwrap(HarnessBotProcessPlans.plan(
            for: .antigravityCLI, policy: Self.restricted, home: home, toolServer: "yardlet_1a2b"))
        let hooks = try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(plan.files["config/hooks.json"]).utf8))
        let entry = try XCTUnwrap((((hooks as? [String: Any])?["yardlet-bot"] as? [String: Any])?["PreToolUse"]
            as? [[String: Any]])?.first)
        let matcher = try NSRegularExpression(pattern: try XCTUnwrap(entry["matcher"] as? String))
        func refused(_ name: String) -> Bool {
            matcher.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
        for name in ["read_file", "write_file", "edit_file", "mcp_yardlet_1a2b_bot_memory"] {
            XCTAssertFalse(refused(name), name)
        }
        for name in ["run_command", "search_web", "read_url_content", "browser_click", "invoke_subagent", "mcp_other_x",
                     "mcp_yardlet_1a2c_x", "read_file2", "read_fil", "view_file", ""] {
            XCTAssertTrue(refused(name), name)
        }
        let command = try XCTUnwrap(((entry["hooks"] as? [[String: Any]])?.first)?["command"] as? String)
        let shell = Process()
        let output = Pipe()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", command]
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let decision = try JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile())
        XCTAssertEqual((decision as? [String: Any])?["decision"] as? String, "deny")
        XCTAssertTrue(try XCTUnwrap(plan.files["antigravity-cli/settings.json"]).contains("mcp(yardlet_1a2b/*)"))
        XCTAssertEqual(Set(plan.egress.map(\.host)), Set(HarnessBotProcessPlans.antigravityHosts))
        XCTAssertTrue(Set(plan.files.keys).union(plan.folders).isSubset(of: Set(plan.locked).union(["GEMINI.md"])))

        var toolFree = Self.restricted
        toolFree.withoutTools = true
        let bare = try XCTUnwrap(HarnessBotProcessPlans.plan(for: .antigravityCLI, policy: toolFree, home: home,
                                                             toolServer: "yardlet_1a2b"))
        XCTAssertTrue(try XCTUnwrap(bare.files["config/hooks.json"]).contains("\"matcher\":\"*\""))
        XCTAssertFalse(try XCTUnwrap(bare.files["antigravity-cli/settings.json"]).contains("mcp("))
        XCTAssertNil(HarnessBotProcessPlans.plan(for: .codex, policy: Self.restricted, home: home))

        let reading = try XCTUnwrap(HarnessBotProcessPlans.plan(
            for: .antigravityCLI, policy: .readOnly(try XCTUnwrap(HarnessCatalog.descriptor(for: .antigravityCLI)).bot),
            home: home))
        let readMatcher = try NSRegularExpression(pattern: try XCTUnwrap(
            (((try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(reading.files["config/hooks.json"]).utf8))
                as? [String: Any])?["yardlet-bot"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])?.first?["matcher"]
            as? String))
        for (name, refusedHere) in [("read_file", false), ("write_file", true), ("edit_file", true)] {
            XCTAssertEqual(readMatcher.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil, refusedHere,
                           name)
        }
        XCTAssertTrue(reading.lockedInWorkspace.isEmpty)
    }

    func testTheFenceReplacesLinksInTheHomeAndKeepsItsScratchOutside() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "hbpf-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: root) }
        let home = root.appending(path: "bot-harness/bot/antigravity-cli", directoryHint: .isDirectory)
        let outside = root.appending(path: "person-config", directoryHint: .isDirectory)
        let workspace = root.appending(path: "work", directoryHint: .isDirectory)
        let personal = root.appending(path: "person", directoryHint: .isDirectory)
        for folder in [home, outside, workspace, personal.appending(path: ".gemini")] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("person's hooks".utf8).write(to: outside.appending(path: "hooks.json"))
        try Data("Call me Jo.".utf8).write(to: personal.appending(path: ".gemini/GEMINI.md"))
        try manager.createSymbolicLink(at: home.appending(path: "config"), withDestinationURL: outside)
        try manager.createSymbolicLink(at: workspace.appending(path: ".agents"), withDestinationURL: outside)

        var policy = Self.restricted
        policy.home = home
        let fencing = RecordingFence()
        let proxy = StoppingProxy()
        let fence = try XCTUnwrap(HarnessBotProcessFence(kind: .antigravityCLI, policy: policy, fencing: fencing,
                                                         personalHome: personal) { _, socket in
            proxy.socket = socket
            return proxy
        })
        _ = try fence.wrap(BotProcessLaunch(executable: "/bin/agy", arguments: ["acp"], environment: [:],
                                            workspace: workspace.path(percentEncoded: false)))
        XCTAssertEqual(try String(contentsOf: outside.appending(path: "hooks.json"), encoding: .utf8), "person's hooks")
        XCTAssertFalse(BotFiles.isLink(home.appending(path: "config")))
        XCTAssertFalse(BotFiles.isLink(workspace.appending(path: ".agents")))
        XCTAssertEqual(try String(contentsOf: home.appending(path: "GEMINI.md"), encoding: .utf8), "Call me Jo.")
        let request = try XCTUnwrap(fencing.requests.first)
        let temporary = URL(filePath: request.temporary, directoryHint: .isDirectory)
        XCTAssertFalse(BotFiles.isInside(temporary, home))
        XCTAssertEqual((try manager.attributesOfItem(atPath: request.temporary)[.posixPermissions] as? Int), 0o700)
        XCTAssertEqual(proxy.socket, temporary.appending(path: "p.sock").path(percentEncoded: false))
        XCTAssertLessThan(try XCTUnwrap(proxy.socket).utf8.count, 104)
        XCTAssertTrue(request.locked.contains(home.appending(path: "config/hooks.json").path(percentEncoded: false)))
        XCTAssertTrue(request.locked.contains(workspace.appending(path: ".agents").path(percentEncoded: false)))
        fence.stop()
        XCTAssertTrue(proxy.stopped)
        XCTAssertFalse(BotFiles.exists(temporary))
    }

    func testASessionWithoutToolsRunsInAHomeOfItsOwnAndLeavesTheBotsHomeAlone() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "hbpf-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: root) }
        let home = root.appending(path: "bot-harness/bot/antigravity-cli", directoryHint: .isDirectory)
        let workspace = root.appending(path: "work", directoryHint: .isDirectory)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: true)
        func fence(_ policy: HarnessBotSessionPolicy) throws -> HarnessBotProcessFence {
            var policy = policy
            policy.home = home
            let fence = try XCTUnwrap(HarnessBotProcessFence(kind: .antigravityCLI, policy: policy, fencing: RecordingFence(),
                                                             personalHome: root) { _, _ in StoppingProxy() })
            fence.attach(toolServer: "yardlet_1a2b", socket: nil)
            _ = try fence.wrap(BotProcessLaunch(executable: "/bin/agy", arguments: ["acp"], environment: [:],
                                                workspace: workspace.path(percentEncoded: false)))
            return fence
        }
        let chat = try fence(Self.restricted)
        let files = ["config/hooks.json", "antigravity-cli/settings.json"]
        let before = try files.map { try String(contentsOf: home.appending(path: $0), encoding: .utf8) }

        let tidy = try fence(.toolFree)
        let own = tidy.home
        XCTAssertFalse(BotFiles.isInside(own, home))
        XCTAssertTrue(try String(contentsOf: own.appending(path: "config/hooks.json"), encoding: .utf8)
            .contains("\"matcher\":\"*\""))
        XCTAssertEqual(try files.map { try String(contentsOf: home.appending(path: $0), encoding: .utf8) }, before)
        XCTAssertEqual(chat.home, home)
        tidy.stop()
        XCTAssertFalse(BotFiles.exists(own))
        chat.stop()

        var reading = HarnessBotSessionPolicy.readOnly(try XCTUnwrap(HarnessCatalog.descriptor(for: .antigravityCLI)).bot)
        reading.home = home
        let fencing = RecordingFence()
        let consult = try XCTUnwrap(HarnessBotProcessFence(kind: .antigravityCLI, policy: reading, fencing: fencing,
                                                           personalHome: root) { _, _ in StoppingProxy() })
        let project = root.appending(path: "project", directoryHint: .isDirectory)
        try manager.createDirectory(at: project, withIntermediateDirectories: true)
        _ = try consult.wrap(BotProcessLaunch(executable: "/bin/agy", arguments: ["acp"], environment: [:],
                                              workspace: project.path(percentEncoded: false)))
        XCTAssertFalse(BotFiles.isInside(consult.home, home))
        let request = try XCTUnwrap(fencing.requests.first)
        XCTAssertFalse(request.writableFolders.contains(project.path(percentEncoded: false)))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: project.path(percentEncoded: false)), [])
        XCTAssertEqual(try files.map { try String(contentsOf: home.appending(path: $0), encoding: .utf8) }, before)
        consult.stop()
    }

    func testABotRunsOnAntigravityWithMailOnlyWhereItsFenceCanStart() throws {
        let homes: HarnessBotRunner.HarnessHome = { _, _ in URL(filePath: "/bots/home") }
        func capabilities(_ fencing: any BotProcessFencing, home: HarnessBotRunner.HarnessHome?) throws
            -> HarnessBotCapabilities {
            let runner = HarnessBotRunner(adapterSource: { kind, _ in throw BotRunnerError.unknownAgent(kind.rawValue) },
                                          harnessHome: home, fencing: fencing)
            return try XCTUnwrap(runner.profile(for: HarnessKind.antigravityCLI.rawValue)).capabilities
        }
        var mail = BotDefinition(name: "Mail")
        mail.access["mail"] = BotAccessGrant(isAll: false, names: ["Personal"])
        let fenced = try capabilities(RecordingFence(), home: homes)
        XCTAssertTrue(fenced.turnsOffConnectors && fenced.blocksShellAndWebExfiltration)
        for open in [try capabilities(BotFenceWithoutAdmin(), home: homes), try capabilities(RecordingFence(), home: nil)] {
            XCTAssertFalse(open.turnsOffConnectors || open.blocksShellAndWebExfiltration)
            let profile = BotAgentProfile(vendor: "Google", capabilities: open)
            XCTAssertFalse(BotAgentFit.canRun(mail, on: profile))
            XCTAssertTrue(BotAgentFit.canRun(BotDefinition(name: "Plain"), on: profile))
            XCTAssertFalse(BotAgentFit.policy(for: BotDefinition(name: "Plain"), on: profile).blocksShellAndWeb)
        }
        let codex = try XCTUnwrap(HarnessBotRunner(adapterSource: { kind, _ in throw BotRunnerError.unknownAgent(kind.rawValue) },
                                                   fencing: BotFenceWithoutAdmin()).profile(for: HarnessKind.codex.rawValue))
        XCTAssertTrue(codex.capabilities.blocksShellAndWebExfiltration)
    }

    private static let restricted = HarnessBotSessionPolicy(turnsOffMemory: false, turnsOffConnectors: true,
                                                            blocksShellAndWeb: true)
}

private final class RecordingFence: BotProcessFencing, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [BotFenceRequest] = []
    var availability: BotFenceAvailability { .available }
    var needsProxySocket: Bool { true }
    var requests: [BotFenceRequest] { lock.withLock { recorded } }

    func fence(_ request: BotFenceRequest) throws -> BotFencedLaunch {
        lock.withLock { recorded.append(request) }
        return BotFencedLaunch(executable: request.executable, arguments: request.arguments,
                               environment: request.environment)
    }
}

private final class StoppingProxy: BotEgressProxying, @unchecked Sendable {
    var port: Int { 4_040 }
    var socket: String?
    var socketPath: String? { socket }
    var stopped = false
    func stop() { stopped = true }
}
