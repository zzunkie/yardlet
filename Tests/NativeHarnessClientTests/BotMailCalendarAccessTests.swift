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
        let (broker, center) = try makeBroker(access: "  mail: [Personal, \(Self.personal)]\n  calendar: [\(Self.personal), Apple Calendar]\n")
        let regularID = UUID()
        let regular = try XCTUnwrap(broker.agentToolServer(for: regularID, workspaceRoots: []))
        let regularBefore = try await tools(broker, regular, regularID)

        let botID = UUID()
        let botServer = await broker.agentToolServer(forBot: "bot", localSessionID: botID)
        let bot = try XCTUnwrap(botServer)
        let listed = try await tools(broker, bot, botID)
        let names = listed.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(Array(names.prefix(3)), BotToolCatalog.names)
        let connectorTools = listed.dropFirst(3)
        XCTAssertFalse(connectorTools.isEmpty)
        for tool in connectorTools {
            XCTAssertEqual(tool["annotations"]?["readOnlyHint"], .bool(true), tool["name"]?.stringValue ?? "")
            guard let accounts = tool["inputSchema"]?["properties"]?["account"]?["enum"] else { continue }
            XCTAssertEqual(accounts, .array([.string(Self.personal)]), tool["name"]?.stringValue ?? "")
        }
        let draft = try XCTUnwrap(listed.first { $0["name"]?.stringValue == BotToolCatalog.draft })
        XCTAssertEqual(draft["inputSchema"]?["properties"]?["kind"]?["enum"], .array([.string("mail"), .string("invite")]))
        let everything = String(decoding: try JSONEncoder().encode(ToolJSON.array(listed)), as: UTF8.self).lowercased()
        for hidden in [Self.work, Self.boss, "company.test"] { XCTAssertFalse(everything.contains(hidden), hidden) }
        XCTAssertFalse(names.contains { $0.hasPrefix(AgentToolCatalog.browserToolPrefix) })
        XCTAssertEqual(bot.additionalClaudeAllowedToolNames, names)
        XCTAssertTrue(names.contains("gmail_search_threads"), "\(names)")
        XCTAssertFalse(names.contains("gmail_send_message"))
        XCTAssertEqual(draft["inputSchema"]?["properties"]?["account"]?["enum"], .array([.string(Self.personal)]))
        XCTAssertTrue(names.contains { $0.hasPrefix("apple_calendar_") }, "\(names)")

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
            let botServer = await broker.agentToolServer(forBot: "bot", localSessionID: id)
        let bot = try XCTUnwrap(botServer)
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

    func testABotBrowsesInATemporaryProfileAndNeverOpensThisMacOrTheLocalNetwork() async throws {
        let (broker, _) = try makeBroker(access: "  web: true\n")
        let root = FileManager.default.temporaryDirectory.appending(path: "bot-profiles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let profiles = BrowserTaskProfiles(root: root, profileFolders: { _ in [] })
        let id = UUID()
        let taskID = UUID()
        let server = await broker.agentToolServer(forBot: "bot", localSessionID: id)
        XCTAssertNotNil(server)
        XCTAssertNotNil(broker.agentToolServer(for: taskID, workspaceRoots: []))
        XCTAssertEqual(profiles.choice(for: id), .temporary)
        XCTAssertEqual(profiles.opening(for: id)?.kind, .ephemeral)
        XCTAssertEqual(profiles.opening(for: id)?.publicWebOnly, true)
        XCTAssertFalse(profiles.choose(.shared, for: id))
        XCTAssertEqual(profiles.choice(for: taskID), .shared)
        for address in ["http://127.0.0.1:8080/", "http://localhost:3000", "http://[::1]/", "http://192.168.0.1/",
                        "http://10.1.2.3/", "http://169.254.169.254/latest", "http://printer/", "http://nas.local/",
                        "https://wiki.internal/", "http://[fd00::1]/", "file:///etc/hosts", "chrome://settings",
                        "javascript:alert(1)", "http://0177.0.0.1:8080/", "http://127.1:8080/", "http://127.0.1/",
                        "http://192.168.1/", "http://169.254.43518/", "http://0x7f.0.0.1/", "http://2130706433/",
                        "http://[::127.0.0.1]/", "http://[64:ff9b::127.0.0.1]/", "http://[ff02::1]/",
                        "http://224.0.0.251/", "http://255.255.255.255/", "http://box.tail1234.ts.net/",
                        "http://localhost./", "http://192.0.2.1/", "http://[2001:db8::1]/", "http://[2002:7f00:1::]/",
                        "http://[fec0::1]/"] {
            let allowed = await broker.allowsNavigation(to: address, redirectedFrom: nil, sessionID: id)
            XCTAssertFalse(allowed, address)
        }
        for address in ["https://example.com/news", "http://example.org", "about:blank", "http://8.8.8.8/",
                        "https://[2606:4700::1111]/", "https://news.ycombinator.com./"] {
            let allowed = await broker.allowsNavigation(to: address, redirectedFrom: nil, sessionID: id)
            XCTAssertTrue(allowed, address)
        }
        let redirected = await broker.allowsNavigation(to: "http://127.0.0.1/", redirectedFrom: "https://example.com",
                                                       sessionID: id)
        XCTAssertFalse(redirected)
        let task = await broker.allowsNavigation(to: "http://localhost:3000", redirectedFrom: nil, sessionID: taskID)
        XCTAssertTrue(task)
        let download = await broker.allowsAgentDownload(from: "https://example.com/a.zip", fileName: "a.zip", sessionID: id)
        XCTAssertFalse(download)
        broker.releaseAgentTools(for: id)
        XCTAssertEqual(profiles.choice(for: id), .shared)
    }

    func testOnlyCalendarsThatCanSendInvitationsTakeAnInviteDraft() throws {
        let center = Self.center()
        var definition = BotDefinition(name: "Day")
        definition.access["calendar"] = .all
        let context = ConnectorToolContext(taskID: UUID(), scope: ConnectorTaskScope(
            harness: .codex, bot: BotConnectorAccess(access: BotAccess(definition))))
        XCTAssertEqual(center.botDraftAccounts(for: context, kind: .calendar), [Self.personal, Self.boss])
        XCTAssertEqual(center.botDraftAccounts(for: context, kind: .mail), [])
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
        func gmail(_ address: String) -> ConnectorRecord {
            let endpoint = LocalConnectorService.gmail.workspaceEndpoints[0]
            let tools = [ConnectorToolSchema.tool("search_threads", "Search threads", "Finds threads.", properties: [:],
                                                  readOnly: true),
                         ConnectorToolSchema.tool("send_message", "Send message", "Sends mail.", properties: [:],
                                                  readOnly: false)]
            var record = ConnectorRecord(name: "Gmail", slug: "gmail", serverURL: endpoint.url, authorization: .oauth,
                                         status: .connected, tools: tools, toolsUpdatedAt: .now, localService: .gmail,
                                         account: address)
            record.workspaceToolEndpoints = ["search_threads": endpoint, "send_message": endpoint]
            return record
        }
        let apple = ConnectorRecord(name: "Apple Calendar", slug: "apple_calendar",
                                    serverURL: LocalConnectorService.appleCalendar.address, status: .connected,
                                    presetID: "apple-calendar", localService: .appleCalendar)
        let records = [mail("Personal", personal), mail("Work", work), calendar(personal), calendar(boss),
                       gmail(personal), gmail(work), apple]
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
