import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class BotToolLiveTests: XCTestCase {
    func testLiveBotsRememberAndPromiseThroughYardletsOwnTools() async throws {
        let environment = ProcessInfo.processInfo.environment
        var adapters: [(HarnessKind, any HarnessAdapter)] = []
        if let path = environment["NHC_CLAUDE_LIVE_BINARY"] {
            adapters.append((.claudeCode, ClaudeAdapter(executableURL: URL(filePath: path), asksForNextMessageSuggestions: { false })))
        }
        if let path = environment["NHC_CODEX_LIVE_BINARY"] {
            adapters.append((.codex, CodexAdapter(executableURL: URL(filePath: path))))
        }
        guard !adapters.isEmpty else { throw XCTSkip("Set NHC_CLAUDE_LIVE_BINARY or NHC_CODEX_LIVE_BINARY") }
        for (harness, adapter) in adapters {
            try await check(harness, adapter)
        }
    }

    private func check(_ harness: HarnessKind, _ adapter: any HarnessAdapter) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "nhc-bot-tools-\(UUID().uuidString.prefix(8))",
                                                                    directoryHint: .isDirectory).resolvingSymlinksInPath()
        let folder = root.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let socket = root.appending(path: "tools.sock").path(percentEncoded: false)
        let broker = AgentToolBroker(
            environment: AgentToolBroker.Environment(
                executableURL: URL(filePath: ProcessInfo.processInfo.environment["NHC_YARDLET_MCP_BINARY"]
                    ?? Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appending(path: "yardlet-mcp")
                        .path(percentEncoded: false)),
                endpoint: socket, privateDirectory: root, isEnabled: { false }),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in BrowserAgentPage(cdp: ScriptedCDP()) }))
        let listener = try UnixSocketListener(path: socket) { body, peer in await broker.respond(to: body, peer: peer) }
        defer { listener.stop() }

        let store = try BotStateStore(url: nil)
        try store.registerBot("bot", workspaceID: "home")
        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Heron\n",
                                                      instructions: "You help the person remember things."),
                                botID: "bot", summary: "created")
        let turns = BotTurnContexts()
        broker.bots = BotToolService(store: store, turns: turns)
        let runner = HarnessBotRunner(
            adapterSource: { _, _ in adapter }, turnTimeout: .seconds(240),
            toolServer: { botID, id, harness in
                await MainActor.run { broker.agentToolServer(forBot: botID, localSessionID: id, harness: harness) }
            },
            releaseTools: { id in await MainActor.run { broker.releaseAgentTools(for: id) } })
        let runtime = BotRuntime(botID: "bot", store: store, runner: runner,
                                 log: BotArchiveConversationLog(conversationID: UUID(),
                                                                store: SQLiteConversationArchiveStore(inMemory: true)),
                                 workingFolder: folder, target: BotTarget(harnessID: harness.rawValue), turns: turns)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: tomorrow)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        await runtime.enqueue(.person("My sister's name is Mina; please remember that. Also remind me on \(day) at "
            + "09:00 local time to call her. Use your Yardlet tools for both, then reply with the single word DONE."))
        await runtime.untilIdle()
        let report = await runtime.reports.last
        print("NHC_BOT_TOOLS_LIVE \(harness.rawValue) outcome=\(String(describing: report?.result.outcome)) "
            + "reply=\(report?.result.reply ?? "") notices=\(report?.notices.map(\.kind) ?? [])")
        let memories = try store.memories(forBot: "bot")
        let promises = try store.promises(botID: "bot", statuses: [.open])
        print("NHC_BOT_TOOLS_LIVE \(harness.rawValue) memories=\(memories.map { "\($0.text) [\($0.provenance)]" }) "
            + "promises=\(promises.map { "\($0.whenSpec) \($0.task)" })")
        XCTAssertTrue(report?.result.succeeded == true, harness.rawValue)
        XCTAssertTrue(memories.contains { $0.text.contains("Mina") && $0.status == .active && $0.provenance == .person },
                      harness.rawValue)
        XCTAssertEqual(promises.count, 1, harness.rawValue)
        if case let .once(moment)? = promises.first?.trigger {
            XCTAssertTrue(Calendar.current.isDate(moment, inSameDayAs: tomorrow), "\(harness.rawValue): \(moment)")
        } else {
            XCTFail("\(harness.rawValue): the promise has no time")
        }
        XCTAssertTrue(report?.notices.contains { $0.kind == .remembered } == true, harness.rawValue)
        XCTAssertTrue(try store.activity(botID: "bot").contains { $0.kind == BotActivityKind.promiseMade }, harness.rawValue)

        let sessionID = report?.session?.sessionID
        await runtime.stop()
        XCTAssertTrue(broker.botSessions.isEmpty, "\(harness.rawValue) kept a bot session's tools after it closed")
        if let codex = adapter as? CodexAdapter, let sessionID {
            try? await codex.archiveProviderSession(providerSessionID: sessionID)
        }
        if harness == .claudeCode {
            let path = folder.path(percentEncoded: false)
            let name = (path.hasSuffix("/") ? String(path.dropLast()) : path).map { $0.isLetter || $0.isNumber ? $0 : "-" }
            let project = FileManager.default.homeDirectoryForCurrentUser
                .appending(path: ".claude/projects/\(String(name))", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: project.path(percentEncoded: false)) {
                try? FileManager.default.removeItem(at: project)
            }
        }
    }
}
