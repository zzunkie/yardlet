import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class BotMailCalendarAccessTests: XCTestCase {
    private static let personal = "personal@example.test"
    private static let work = "work@company.test"
    private static let boss = "boss@company.test"

    func testABotSeesOnlyTheAccountsItsDefinitionListsAndUnlistedOnesDoNotExist() async throws {
        let (broker, center) = try makeBroker(access: "  mail: [Personal]\n  calendar: [\(Self.personal)]\n")
        let regularID = UUID()
        let regular = try XCTUnwrap(broker.agentToolServer(for: regularID, workspaceRoots: []))
        let regularBefore = try await tools(broker, regular, regularID)

        let botID = UUID()
        let bot = try XCTUnwrap(broker.agentToolServer(forBot: "bot", localSessionID: botID))
        let listed = try await tools(broker, bot, botID)
        let names = listed.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(Array(names.prefix(3)), BotToolCatalog.names)
        let connectorTools = listed.dropFirst(3)
        XCTAssertFalse(connectorTools.isEmpty)
        for tool in connectorTools {
            XCTAssertEqual(tool["annotations"]?["readOnlyHint"], .bool(true), tool["name"]?.stringValue ?? "")
            XCTAssertEqual(tool["inputSchema"]?["properties"]?["account"]?["enum"], .array([.string(Self.personal)]),
                           tool["name"]?.stringValue ?? "")
        }
        let draft = try XCTUnwrap(listed.first { $0["name"]?.stringValue == BotToolCatalog.draft })
        XCTAssertEqual(draft["inputSchema"]?["properties"]?["kind"]?["enum"], .array([.string("mail"), .string("invite")]))
        let everything = String(decoding: try JSONEncoder().encode(ToolJSON.array(listed)), as: UTF8.self).lowercased()
        for hidden in [Self.work, Self.boss, "company.test"] { XCTAssertFalse(everything.contains(hidden), hidden) }
        XCTAssertFalse(names.contains { $0.hasPrefix(AgentToolCatalog.browserToolPrefix) })
        XCTAssertTrue(bot.additionalClaudeAllowedToolNames.allSatisfy(names.contains), "\(bot.additionalClaudeAllowedToolNames)")

        let search = try XCTUnwrap(names.first { $0.hasSuffix("search_messages") })
        let unlisted = await broker.handle(call(bot, botID, search, ["account": .string(Self.work)]))
        let missing = await broker.handle(call(bot, botID, search, ["account": .string("nobody@nowhere.test")]))
        XCTAssertTrue(unlisted.isError)
        XCTAssertEqual(unlisted.text.replacingOccurrences(of: Self.work, with: "X"),
                       missing.text.replacingOccurrences(of: "nobody@nowhere.test", with: "X"))
        let everyTool = await center.connectorTools(for: ConnectorToolContext(taskID: regularID))
        let send = try XCTUnwrap(everyTool.compactMap { $0["name"]?.stringValue }.first { $0.hasSuffix("send_draft") })
        let write = await broker.handle(call(bot, botID, send, ["account": .string(Self.personal), "draftId": .string("1")]))
        let made = await broker.handle(call(bot, botID, "mail_made_up", ["account": .string(Self.personal)]))
        XCTAssertEqual(write.text.replacingOccurrences(of: send, with: "X"), made.text.replacingOccurrences(of: "mail_made_up", with: "X"))
        for refusal in [unlisted, write] {
            for hidden in [Self.boss, "work@", "boss@"] { XCTAssertFalse(refusal.text.lowercased().contains(hidden), refusal.text) }
        }

        let offAccount = draftCall(bot, botID, account: Self.work, to: "amy@example.com")
        let noAccount = draftCall(bot, botID, account: "nobody@nowhere.test", to: "amy@example.com")
        let offDraft = await broker.handle(offAccount)
        let noDraft = await broker.handle(noAccount)
        XCTAssertTrue(offDraft.isError)
        XCTAssertEqual(offDraft.text, noDraft.text)
        XCTAssertTrue(offDraft.text.contains(Self.personal), offDraft.text)

        let regularAfter = try await tools(broker, regular, regularID)
        XCTAssertEqual(regularAfter, regularBefore)
        let regularText = String(decoding: try JSONEncoder().encode(ToolJSON.array(regularAfter)), as: UTF8.self)
        XCTAssertTrue(regularText.contains(Self.work))
        XCTAssertFalse(regularAfter.contains { BotToolCatalog.names.contains($0["name"]?.stringValue ?? "") })
    }

    func testABotWithoutMailOrCalendarGetsNoDraftToolAndWebOnlyWhenItReadsNeither() async throws {
        let cases: [(String, Bool)] = [("", false), ("  web: true\n", true), ("  web: true\n  mail: all\n", false)]
        for (access, web) in cases {
            let (broker, _) = try makeBroker(access: access)
            let id = UUID()
            let bot = try XCTUnwrap(broker.agentToolServer(forBot: "bot", localSessionID: id))
            let names = try await tools(broker, bot, id).compactMap { $0["name"]?.stringValue }
            XCTAssertEqual(names.contains(BotToolCatalog.draft), access.contains("mail"), access)
            XCTAssertEqual(names.contains(AgentToolCatalog.navigate), web, access)
            XCTAssertFalse(names.contains(AgentToolCatalog.evaluate), access)
            XCTAssertFalse(names.contains(AgentToolCatalog.click), access)
            if access.isEmpty { XCTAssertEqual(names, [BotToolCatalog.memory, BotToolCatalog.promise]) }
            let clicked = await broker.handle(call(bot, id, AgentToolCatalog.click, [:]))
            XCTAssertTrue(clicked.isError && clicked.text.contains("has no tool named"), clicked.text)
        }
    }

    private func makeBroker(access: String) throws -> (AgentToolBroker, ConnectorCenter) {
        let store = try BotStateStore(url: nil)
        try store.registerBot("bot", workspaceID: "home")
        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\n"
            + (access.isEmpty ? "" : "access:\n" + access), instructions: ""), botID: "bot", summary: "created")
        let center = Self.center()
        let broker = AgentToolBroker(
            environment: AgentToolBroker.Environment(
                executableURL: URL(filePath: "/bin/sh"), endpoint: "/tmp/Yardlet-tools-test/tools.sock",
                privateDirectory: URL(filePath: "/tmp/Yardlet-tools-test"), isEnabled: { true }),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in BrowserAgentPage(cdp: ScriptedCDP()) }))
        broker.connectors = center
        broker.bots = BotToolService(store: store, turns: BotTurnContexts())
        return (broker, center)
    }

    private static func center() -> ConnectorCenter {
        func mail(_ name: String, _ address: String) -> ConnectorRecord {
            let server = MailServerPreset.preset(id: "gmail")!.settings(for: address)
            return ConnectorRecord(name: name, slug: "mail", serverURL: IMAPMailSession.address(server), authorization: .token,
                                   status: .connected, localService: .imapMail, account: address, mailServer: server)
        }
        func calendar(_ address: String) -> ConnectorRecord {
            ConnectorRecord(name: "Outlook Calendar", slug: "outlook_calendar",
                            serverURL: URL(string: "https://graph.microsoft.test/\(address)")!, authorization: .oauth,
                            status: .connected, localService: .outlookCalendar, account: address)
        }
        let records = [mail("Personal", personal), mail("Work", work), calendar(personal), calendar(boss)]
        let environment = ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(records: records), credentials: InMemoryConnectorCredentialStore(),
            http: FakeGoogle(), userAgent: FakeUserAgent(), sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9")
        return ConnectorCenter(environment: environment)
    }

    private func call(_ launch: AgentToolServerLaunch, _ id: UUID, _ tool: String, _ arguments: [String: ToolJSON]) -> AgentToolCall {
        AgentToolCall(token: launch.environment[AgentToolEnvironment.token] ?? "", session: id.uuidString, tool: tool,
                      arguments: .object(arguments))
    }

    private func draftCall(_ launch: AgentToolServerLaunch, _ id: UUID, account: String, to: String) -> AgentToolCall {
        call(launch, id, BotToolCatalog.draft, ["action": .string("propose"), "kind": .string("mail"),
                                                "account": .string(account), "to": .array([.string(to)]),
                                                "subject": .string("Hi"), "body": .string("Hello")])
    }

    private func tools(_ broker: AgentToolBroker, _ launch: AgentToolServerLaunch, _ id: UUID) async throws -> [ToolJSON] {
        let list = await broker.list(call(launch, id, "", [:]))
        return try XCTUnwrap(list).tools
    }
}
