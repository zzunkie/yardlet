import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class ConnectorsRenderingTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    private static func tools(_ count: Int) -> [ToolJSON] {
        (0..<count).map { .object(["name": .string("tool_\($0)")]) }
    }

    static let records: [ConnectorRecord] = [
        ConnectorRecord(name: "Linear", slug: "linear", serverURL: URL(string: "https://mcp.linear.app/mcp")!,
                        authorization: .oauth, status: .connected, tools: tools(23), presetID: "linear"),
        ConnectorRecord(name: "Notion", slug: "notion", serverURL: URL(string: "https://mcp.notion.com/mcp")!,
                        authorization: .oauth, status: .connected, tools: tools(14), presetID: "notion"),
        ConnectorRecord(name: "Slack", slug: "slack", serverURL: URL(string: "https://mcp.slack.com/mcp")!,
                        authorization: .oauth, status: .signInRequired, presetID: "slack", oauthClientID: "1234.5678"),
        ConnectorRecord(name: "Gmail", slug: "gmail", serverURL: GoogleOAuth.Endpoints.live.gmailAPI,
                        authorization: .oauth, status: .notConnected, presetID: "gmail", localService: .gmail),
        ConnectorRecord(name: "GitHub", slug: "github", serverURL: URL(string: "https://api.githubcopilot.com/mcp/")!,
                        authorization: .token, status: .connected, tools: tools(41), presetID: "github"),
        ConnectorRecord(name: "Browserbase", slug: "browserbase", serverURL: URL(string: "https://mcp.browserbase.com/mcp")!,
                        authorization: .token, status: .connected, tools: tools(6), presetID: "browserbase",
                        tokenQueryParameter: "browserbaseApiKey")
    ]

    private func center(installed: Set<String> = []) throws -> ConnectorCenter {
        let root = FileManager.default.temporaryDirectory.appending(path: "connectors-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        let claude = root.appending(path: "claude.json")
        try Data(ConnectorDirectoryTests.claudeFixture.utf8).write(to: claude)
        let codex = root.appending(path: "codex", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try Data(ConnectorDirectoryTests.codexFixture.utf8).write(to: codex.appending(path: "config.toml"))
        var environment = ConnectorCenter.Environment(
            repository: InMemoryConnectorRepository(records: Self.records), credentials: InMemoryConnectorCredentialStore(),
            http: FakeConnectorServer(), userAgent: FakeUserAgent(), sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9")
        environment.nativeHomes = {
            [NativeMCPHome(kind: .claude(file: claude), account: "developer@example.test"), NativeMCPHome(kind: .codex(home: codex))]
        }
        environment.locateProgram = { installed.contains($0) ? URL(filePath: "/opt/homebrew/bin/\($0)") : nil }
        environment.home = root
        return ConnectorCenter(environment: environment)
    }

    func testTheSettingsPageDraws() async throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let center = try center()
        await center.loadNativeInventory()
        XCTAssertEqual(center.importSuggestions.map(\.name), ["docs", "clobe", "docs.v2"],
                       "Linear, Gmail, GitHub and Browserbase are added already")
        let size = NSSize(width: 820, height: 1500)
        let captures = try WindowlessRender.hostedInBothAppearances("settings-connectors", in: directory, size: size,
                                                                     passes: 12) { appearance in
            SettingsCenterView(size: CGSize(width: size.width, height: size.height),
                               initialSection: SettingsSection.connectors.rawValue,
                               notificationCenter: SilentNotificationCenter(), connectors: center)
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }

        let host = WindowlessRender.Host(ConnectorSettingsView(center: center).padding(20)
            .frame(width: 640, height: 1400, alignment: .top), size: NSSize(width: 640, height: 1400))
        defer { host.close() }
        host.settle(passes: 12)
        let spoken = host.accessibilityElements().map { "\($0.label) \($0.value)" }
        for text in ["Linear", "Slack", L10n.string("Reconnect"), L10n.string("Use claude.ai account connectors"),
                     L10n.string("You use these elsewhere"), "clobe", L10n.string("Your connectors"),
                     L10n.string("Needs sign-in")] {
            XCTAssertTrue(spoken.contains { $0.contains(text) }, "No \(text): \(spoken)")
        }
    }

    func testTheExternalAgentGroupDrawsOffAndOn() throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let folder = URL(filePath: "/tmp/yx-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        roots.append(folder)
        final class Listener: ExternalAgentListening { func stop() {} }
        let bridge = ExternalAgentBridge(environment: ExternalAgentBridge.Environment(
            directory: folder.appending(path: ExternalAgentToolCatalog.directoryName),
            defaults: UserDefaults(suiteName: "external-agents-render-\(UUID().uuidString)")!,
            helperPath: "/Applications/Yardlet.app/Contents/Helpers/yardlet-mcp", listen: { _, _ in Listener() }))
        let size = NSSize(width: 600, height: 340)
        for state in ["off", "on"] {
            bridge.setOn(state == "on")
            let captures = try WindowlessRender.hostedInBothAppearances("settings-external-agents-\(state)", in: directory,
                                                                         size: size, passes: 8) { appearance in
                ExternalAgentBridgeSettings(bridge: bridge)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)
            }
            for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
        }
        let host = WindowlessRender.Host(ExternalAgentBridgeSettings(bridge: bridge).padding(20)
            .frame(width: size.width, height: size.height, alignment: .top), size: size)
        defer { host.close() }
        host.settle(passes: 8)
        let spoken = host.accessibilityElements().map { "\($0.label) \($0.value)" }
        for text in [L10n.string("Copy command"), L10n.string("Copy JSON"), L10n.string("Rotate token"),
                     "--external-client 'Claude Desktop'"] {
            XCTAssertTrue(spoken.contains { $0.contains(text) }, "No \(text): \(spoken)")
        }
        XCTAssertFalse(spoken.contains { $0.contains((try? String(contentsOf: bridge.tokenURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "-") }, "The token itself is never shown")
        bridge.setOn(false)
    }

    func testTheApprovalAlertOffersOnlyAllowOnceAndDenyAndShowsTheNextRequest() async throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let folder = URL(filePath: "/tmp/yx-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        roots.append(folder)
        final class Listener: ExternalAgentListening { func stop() {} }
        final class Host: ExternalAgentHosting {
            var calls: [String] = []
            func externalAgentApprovalCard(tool: String, arguments: ToolJSON, client: String,
                                           callerID: UUID) async -> Result<ExternalAgentApprovalCard, ExternalAgentRefusal> {
                .success(ExternalAgentApprovalCard(target: "Project: site\nHarness: Codex",
                                                   preview: arguments["prompt"]?.stringValue ?? ""))
            }
            func callExternalAgentTool(named name: String, arguments: ToolJSON, client: String,
                                       callerID: UUID) async -> AgentToolResult {
                calls.append(arguments["prompt"]?.stringValue ?? "")
                return .text("started")
            }
            func externalAgentApprovalsChanged(added: ExternalAgentApproval?, removed: [UUID],
                                           isPending: @escaping @MainActor (UUID) -> Bool) {}
        }
        let host = Host()
        let bridge = ExternalAgentBridge(environment: ExternalAgentBridge.Environment(
            directory: folder.appending(path: ExternalAgentToolCatalog.directoryName),
            defaults: UserDefaults(suiteName: "external-agents-alert-\(UUID().uuidString)")!,
            listen: { _, _ in Listener() }))
        bridge.host = host
        bridge.setOn(true)
        defer { bridge.setOn(false) }
        let token = try String(contentsOf: bridge.tokenURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        func ask(_ prompt: String) -> Task<AgentToolResult, Never> {
            Task {
                let call = AgentToolCall(token: token, session: "external:Hermes", tool: SessionToolCatalog.createTask,
                                         arguments: .object(["prompt": .string(prompt)]))
                let reply = await bridge.respond(to: (try? JSONEncoder().encode(call)) ?? Data())
                return (try? JSONDecoder().decode(AgentToolResult.self, from: reply)) ?? .error("unreadable")
            }
        }
        let window = WindowlessRender.Host(Color.clear.frame(width: 520, height: 360)
            .modifier(ExternalAgentApprovalAlert(bridge: bridge)), size: NSSize(width: 520, height: 360), titled: true,
            alpha: 0)
        defer { window.close() }
        window.window.ignoresMouseEvents = true
        window.window.orderFrontRegardless()
        let first = ask("Free up disk space on the build Mac")
        let second = ask("Summarize yesterday's failing CI runs")
        await window.settle(until: { bridge.approvals.count == 2 && window.window.attachedSheet != nil })
        func buttons() -> [NSButton] {
            func all(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return window.window.attachedSheet?.contentView.map(all) ?? []
        }
        XCTAssertEqual(Set(buttons().map(\.title)), [L10n.string("Allow once"), L10n.string("Deny")],
                       "No Always allow")
        let sheet = try XCTUnwrap(window.window.attachedSheet?.contentView)
        try WindowlessRender.writePNG(try WindowlessRender.capture(sheet),
                                      to: directory.appending(path: "external-agent-approval-alert.png"))
        try XCTUnwrap(buttons().first { $0.title == L10n.string("Allow once") }).performClick(nil)
        let started = await first.value
        XCTAssertEqual(started.text, "started")
        await window.settle(until: { bridge.approvals.count == 1 && window.window.attachedSheet != nil
            && buttons().contains { $0.title == L10n.string("Deny") } })
        try XCTUnwrap(buttons().first { $0.title == L10n.string("Deny") }).performClick(nil)
        let denied = await second.value
        XCTAssertEqual(denied.failure?.kind, .refused)
        XCTAssertEqual(host.calls, ["Free up disk space on the build Mac"])
    }

    func testTheSettingsPageSaysWhenSavedConnectorsCannotBeRead() async throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let root = FileManager.default.temporaryDirectory.appending(path: "connectors-unreadable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        let file = root.appending(path: "connectors.json")
        try Data(#"{"version": 1, "connectors": [{"name": "Linear", "kind": "from-a-newer-yardlet"}]}"#.utf8).write(to: file)
        let center = ConnectorCenter(environment: ConnectorCenter.Environment(
            repository: FileConnectorRepository(fileURL: file), credentials: InMemoryConnectorCredentialStore(),
            http: FakeConnectorServer(), userAgent: FakeUserAgent(), sha256: MacOAuthUserAgent.sha256, clientVersion: "9.9"))
        XCTAssertTrue(center.cannotReadSavedSettings)
        let size = NSSize(width: 820, height: 640)
        let captures = try WindowlessRender.hostedInBothAppearances("settings-connectors-unreadable", in: directory, size: size,
                                                                     passes: 12) { appearance in
            SettingsCenterView(size: CGSize(width: size.width, height: size.height),
                               initialSection: SettingsSection.connectors.rawValue,
                               notificationCenter: SilentNotificationCenter(), connectors: center)
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }

        let host = WindowlessRender.Host(ConnectorSettingsView(center: center).padding(20)
            .frame(width: 640, height: 600, alignment: .top), size: NSSize(width: 640, height: 600))
        defer { host.close() }
        host.settle(passes: 12)
        let notice = L10n.format("Yardlet couldn't read %@, so your saved connectors aren't shown. The file is left as it is, and changes made here are lost when Yardlet quits.",
                                 "~/.yardlet/connectors.json")
        let spoken = host.accessibilityElements().map { "\($0.label) \($0.value)" }
        XCTAssertTrue(spoken.contains { $0.contains(notice) }, "No notice: \(spoken)")

        try FileManager.default.removeItem(at: file)
        center.setConnector(UUID(), on: false, inTask: UUID())
        try await waitUntil { !center.cannotReadSavedSettings }
        center.finishSaving()
    }

    func testTheAddFormWithARegisteredClientDraws() throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let center = try center()
        let slack = try XCTUnwrap(ConnectorPreset.preset(id: "slack"))
        let size = NSSize(width: 580, height: 660)
        let captures = try WindowlessRender.hostedInBothAppearances("settings-add-slack", in: directory, size: size) { appearance in
            ConnectorAddSheet(center: center, start: .preset(slack), onClose: {})
                .environment(\.colorScheme, appearance.colorScheme)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
    }

    func testTheDirectoryOffersPerplexityComputerAndOnlyTheAgentBridgesOnThisMac() throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let size = NSSize(width: 580, height: 660)
        let none = try center()
        XCTAssertTrue(none.installedLocalBridges.isEmpty)
        let center = try center(installed: ["hermes", "openclaw"])
        XCTAssertEqual(center.installedLocalBridges.map(\.bridge.id), ["hermes-mcp", "openclaw-mcp"])
        for (name, query) in [("perplexity", "perplexity"), ("agents-hermes", "hermes"), ("agents-openclaw", "claw"), ("agents-hidden", "her")] {
            let shown = name == "agents-hidden" ? none : center
            let captures = try WindowlessRender.hostedInBothAppearances("settings-add-\(name)", in: directory, size: size) { appearance in
                ConnectorAddSheet(center: shown, start: .directory, query: query, onClose: {})
                    .environment(\.colorScheme, appearance.colorScheme)
            }
            for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
        }
        let hermes = try XCTUnwrap(center.installedLocalBridges.first?.draft)
        let captures = try WindowlessRender.hostedInBothAppearances("settings-add-hermes-review", in: directory, size: size) { appearance in
            ConnectorAddSheet(center: center, start: .program(hermes), onClose: {})
                .environment(\.colorScheme, appearance.colorScheme)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }

        func spoken(_ center: ConnectorCenter, _ query: String) -> [String] {
            let host = WindowlessRender.Host(ConnectorAddSheet(center: center, start: .directory, query: query, onClose: {}), size: size)
            defer { host.close() }
            host.settle(passes: 8)
            return host.accessibilityElements().map { "\($0.label) \($0.value)" }
        }
        let offered = spoken(center, "")
        for text in [L10n.string("Agents on this Mac"), "Hermes Agent", "OpenClaw"] {
            XCTAssertTrue(offered.contains { $0.contains(text) }, "No \(text): \(offered)")
        }
        XCTAssertTrue(spoken(none, "perplexity").contains { $0.contains("Perplexity Computer") })
        let bare = spoken(none, "")
        for text in [L10n.string("Agents on this Mac"), "Hermes Agent", "OpenClaw"] {
            XCTAssertFalse(bare.contains { $0.contains(text) }, "\(text) without the program: \(bare)")
        }
    }

    func testTheSignInElsewhereQuestionDraws() throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let confirmation = try XCTUnwrap(ConnectorSignInConfirmation(
            connector: "Example", serverURL: URL(string: "https://mcp.example.com/mcp")!,
            signInPage: URL(string: "https://github.com/login/oauth/authorize")!))
        for appearance in WindowlessRender.Appearance.allCases {
            let alert = confirmation.alert()
            alert.window.appearance = NSAppearance(named: appearance.appKitName)
            alert.layout()
            let frame = try XCTUnwrap(alert.window.contentView?.superview ?? alert.window.contentView)
            let bitmap = try WindowlessRender.capture(frame)
            XCTAssertTrue(WindowlessRender.drawsContent(bitmap, step: 6))
            try WindowlessRender.writePNG(bitmap, to: directory.appending(path: "sign-in-elsewhere-\(appearance.suffix).png"))
        }
    }

    func testTheComposerListDraws() throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let states: [String: ConnectorTaskState] = ["Linear": .harnessHasIt, "Notion": .off]
        let list = try XCTUnwrap(ComposerConnectorList.make(
            ComposerConnectorsSlot(sessionServers: [
                HarnessMCPServerStatus(name: "yardlet", state: .connected, toolCount: 120),
                HarnessMCPServerStatus(name: "linear", state: .connected, toolCount: 23),
                HarnessMCPServerStatus(name: "browserbase", state: .failed, toolCount: nil)
            ], carriesYardletConnectors: true),
            connectors: Self.records, taskState: { states[$0.name] ?? .on }))
        let size = NSSize(width: 360, height: 560)
        let content = ComposerConnectorsMenu(list: list, onManage: {}, onSwitch: { _, _ in }, onReconnect: { _ in })
            .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 10))
            .padding(12)
        let captures = try WindowlessRender.hostedInBothAppearances("composer-connectors", in: directory, size: size) { appearance in
            content
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(ParityTheme.canvas)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
        let host = WindowlessRender.Host(content.frame(width: size.width, height: size.height, alignment: .topLeading), size: size)
        defer { host.close() }
        host.settle()
        let spoken = host.accessibilityElements().map { "\($0.label) \($0.value)" }
        for text in [L10n.string("Uses the harness's own server"), L10n.string("Off for this task"), L10n.string("Reconnect"),
                     L10n.format("Use %@ in this task", "GitHub")] {
            XCTAssertTrue(spoken.contains { $0.contains(text) }, "No \(text): \(spoken)")
        }
    }

    func testAStoodInServerDrawsAsUsingYardletsConnector() throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let list = try XCTUnwrap(ComposerConnectorList.make(
            ComposerConnectorsSlot(sessionServers: [
                HarnessMCPServerStatus(name: "yardlet", state: .connected, toolCount: 120),
                HarnessMCPServerStatus(name: "linear", state: .failed, toolCount: nil),
                HarnessMCPServerStatus(name: "sentry", state: .connected, toolCount: 9)
            ], carriesYardletConnectors: true),
            connectors: Array(Self.records.prefix(2)), standInServerNames: ["linear"]))
        XCTAssertEqual(list.needsReconnectionCount, 0)
        let size = NSSize(width: 360, height: 420)
        let content = ComposerConnectorsMenu(list: list, onManage: {}, onSwitch: { _, _ in }, onReconnect: { _ in })
            .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 10))
            .padding(12)
        let captures = try WindowlessRender.hostedInBothAppearances("composer-connectors-stand-in", in: directory, size: size) { appearance in
            content
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(ParityTheme.canvas)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
        let host = WindowlessRender.Host(content.frame(width: size.width, height: size.height, alignment: .topLeading), size: size)
        defer { host.close() }
        host.settle()
        let spoken = host.accessibilityElements().map { "\($0.label) \($0.value)" }
        XCTAssertTrue(spoken.contains { $0.contains(L10n.string("Uses Yardlet's connector")) }, "\(spoken)")
        XCTAssertFalse(spoken.contains { $0.contains(L10n.string("Error")) }, "\(spoken)")
    }

    func testTheRailCardAddsConnectorsAndFollowsAServerStillConnecting() async throws {
        let directory = try WindowlessRender.directory("connectors-qa")
        let list = try XCTUnwrap(ComposerConnectorList.make(
            ComposerConnectorsSlot(sessionServers: [
                HarnessMCPServerStatus(name: "yardlet", state: .connected, toolCount: 120),
                HarnessMCPServerStatus(name: "sentry", state: .pending, toolCount: nil)
            ], carriesYardletConnectors: true),
            connectors: Array(Self.records.prefix(3))))
        var added = 0
        var actions = SessionRailActions()
        actions.connectors = ComposerConnectorEnvironment(
            records: Array(Self.records.prefix(3)), setOn: { _, _ in }, reconnect: { _ in }, openSettings: {},
            addConnector: { added += 1 })
        let size = NSSize(width: 280, height: 260)
        let content = SessionRailConnectorsCard(list: list, actions: actions).padding(12)
        let captures = try WindowlessRender.hostedInBothAppearances("rail-connectors", in: directory, size: size) { appearance in
            content
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(ParityTheme.canvas)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
        let host = WindowlessRender.Host(content.frame(width: size.width, height: size.height, alignment: .topLeading), size: size)
        defer { host.close() }
        host.settle()
        let spoken = host.accessibilityElements().map { "\($0.label) \($0.value)" }
        for text in [L10n.string("Add connectors"), L10n.string("Manage connectors")] {
            XCTAssertTrue(spoken.contains { $0.contains(text) }, "No \(text): \(spoken)")
        }

        let entries = ComposerConnectorsMenu.entries(list: list, onManage: {}, onAdd: { added += 1 },
                                                     onSwitch: nil, onReconnect: nil)
        XCTAssertEqual(entries.prefix(2).map(\.id), ["manage", "add"])
        entries[1].action?()
        XCTAssertEqual(added, 1)

        var reads = 0
        var pauses: [Duration] = []
        await SessionRailConnectorsCard.follow(list, refresh: { reads += 1 }, pause: { pauses.append($0) })
        XCTAssertEqual(reads, 3, "A server still connecting is read again after one and two more seconds")
        XCTAssertEqual(pauses, [.seconds(1), .seconds(2)])
        reads = 0
        await SessionRailConnectorsCard.follow(list, refresh: { reads += 1 }, pause: { _ in throw CancellationError() })
        XCTAssertEqual(reads, 1, "A cancelled pause stops reading")
        let settled = try XCTUnwrap(ComposerConnectorList.make(
            ComposerConnectorsSlot(sessionServers: [HarnessMCPServerStatus(name: "sentry", state: .connected, toolCount: 3)],
                                   carriesYardletConnectors: false),
            connectors: []))
        reads = 0
        await SessionRailConnectorsCard.follow(settled, refresh: { reads += 1 }, pause: { _ in })
        XCTAssertEqual(reads, 1, "A list with nothing connecting is read once")
    }
}

private final class SilentNotificationCenter: SystemNotificationCenter {
    func authorization() async -> SystemNotificationAuthorization { .authorized }
    func requestAuthorization() async -> Bool { true }
    func post(title: String, body: String, identifier: String) async {}
}
