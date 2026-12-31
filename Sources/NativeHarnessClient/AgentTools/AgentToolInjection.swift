import Foundation
import YardletAgentTools

struct AgentToolServerLaunch: Equatable, Sendable {
    var name = AgentToolEnvironment.serverName
    var command: String
    var arguments: [String] = []
    var environment: [String: String]
    var privateDirectory: URL?
    var leftOutServerURLs: [URL] = []

    var additionalClaudeAllowedToolNames: [String] = []

    static let codexToolTimeoutSeconds: Int64 = 1_800

    static var claudeAllowedTools: [String] {
        claudeAllowedToolNames.map { "mcp__\(AgentToolEnvironment.serverName)__\($0)" }
    }

    static let claudeAllowedToolNames: [String] =
        (TaskSuggestionToolCatalog.tools + SessionToolCatalog.tools + SettingsToolCatalog.tools).map(\.name)
            + [TerminalToolCatalog.readTerminal, ScheduleToolCatalog.listRuns, WidgetToolCatalog.showWidget,
               CodeModeToolCatalog.runScript, CodeModeToolCatalog.callTool, AgentToolCatalog.batch,
               ScheduleToolCatalog.list, CodeModeToolCatalog.searchTools,
               SimulatorToolCatalog.list, SimulatorToolCatalog.screenshot,
               SimulatorToolCatalog.snapshot]
            + AgentToolCatalog.unaskedTools + [AgentToolCatalog.navigate]

    var claudeConfig: JSONValue {
        .object(["mcpServers": .object([name: .object([
            "type": .string("stdio"),
            "command": .string(command),
            "args": .array(arguments.map { .string($0) }),
            "env": .object(environment.mapValues { .string($0) })
        ])])])
    }

    var claudeSettings: JSONValue? {
        guard !leftOutServerURLs.isEmpty else { return nil }
        let patterns = leftOutServerURLs.flatMap { [$0.absoluteString, $0.absoluteString + "?*"] }
        return .object(["deniedMcpServers": .array(patterns.map { .object(["serverUrl": .string($0)]) })])
    }

    var codexConfig: JSONValue {
        .object(["mcp_servers": .object([name: .object([
            "command": .string(command),
            "args": .array(arguments.map { .string($0) }),
            "env": .object(environment.mapValues { .string($0) }),
            "required": .bool(true),
            "tool_timeout_sec": .integer(Self.codexToolTimeoutSeconds),
            "default_tools_approval_mode": .string("approve"),
            "tools": .object(Dictionary(uniqueKeysWithValues: AgentToolHarnessApproval.askedByHarness.map {
                ($0, JSONValue.object(["approval_mode": .string("auto")]))
            }))
        ])])])
    }

    var acpServer: JSONValue {
        .object([
            "name": .string(name),
            "command": .string(command),
            "args": .array(arguments.map { .string($0) }),
            "env": .array(environment.keys.sorted().map { key in
                .object(["name": .string(key), "value": .string(environment[key] ?? "")])
            })
        ])
    }

    var piServer: JSONValue {
        .object([
            "command": .string(command),
            "args": .array(arguments.map { .string($0) }),
            "env": .object(environment.mapValues { .string(Self.piLiteral($0)) })
        ])
    }

    static func piLiteral(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "$", with: "$$")
        return escaped.hasPrefix("!") ? "$" + escaped : escaped
    }

    func piExtensionSource() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let name = String(decoding: try encoder.encode(JSONValue.string(self.name)), as: UTF8.self)
        let server = String(decoding: try encoder.encode(piServer), as: UTF8.self)
        return """
            module.exports = function (pi) {
              if (typeof pi.registerMcpServer !== "function") return;
              pi.registerMcpServer(\(name), \(server));
            };

            """
    }

    func writeClaudeConfig(for localSessionID: UUID) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try writePrivateFile(encoder.encode(claudeConfig),
                                    named: "claude-\(localSessionID.uuidString.lowercased()).json")
    }

    func writePiExtension(for localSessionID: UUID) throws -> URL {
        try writePrivateFile(Data(piExtensionSource().utf8), named: Self.piExtensionName(for: localSessionID))
    }

    static func piExtensionName(for localSessionID: UUID) -> String {
        "pi-\(localSessionID.uuidString.lowercased()).cjs"
    }

    func writeLongInstructions(_ text: String?, for localSessionID: UUID) -> String? {
        guard let text, text.utf16.count > YardletInstructionsLaunch.longestDirectText else { return nil }
        return (try? writePrivateFile(Data(text.utf8), named: Self.instructionsName(for: localSessionID)))?.nativePath
    }

    static func instructionsName(for localSessionID: UUID) -> String {
        "instructions-\(localSessionID.uuidString.lowercased()).md"
    }

    private func writePrivateFile(_ data: Data, named name: String) throws -> URL {
        guard let privateDirectory else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "No private directory"])
        }
        let url = privateDirectory.appending(path: name)
        try StateFile.write(data, to: url, isPrivate: true)
        return url
    }
}

enum AgentToolInjectionRoute: Equatable, Sendable {
    case claudeMCPConfig
    case codexThreadConfig
    case acpSessionMCPServers
    case piExtension

    static func route(for harness: HarnessKind) -> AgentToolInjectionRoute? {
        switch HarnessCatalog.descriptor(for: harness)?.transport {
        case .claudeStreamJSON: .claudeMCPConfig
        case .codexAppServer: .codexThreadConfig
        case .acp: .acpSessionMCPServers
        case .piRPC: .piExtension
        default: nil
        }
    }
}

protocol HarnessAgentToolConfiguring: Actor {
    func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) async
}

@MainActor
protocol AgentToolLaunchProviding: AnyObject {
    func agentToolServer(for localSessionID: UUID, workspaceRoots: [URL],
                         connectorScope: ConnectorTaskScope?) -> AgentToolServerLaunch?
    func releaseAgentTools(for localSessionID: UUID)
    func taskTurnEnded(_ localSessionID: UUID, keepsBrowserHandoffs: Bool)
    func scrubBrowserText(_ text: String) -> String
    func noteVaultValues(_ values: [String?])
    func allowsAgentDownload(from address: String?, fileName: String, sessionID: UUID) async -> Bool
    func unreadCallContext(for localSessionID: UUID) -> TaskCallContext?
    func callsWereRead(_ context: TaskCallContext)
    func taskRemoved(_ localSessionID: UUID, discarded: Bool)
    func stopBotsForQuit() async
}

extension AgentToolLaunchProviding {
    func taskTurnEnded(_ localSessionID: UUID, keepsBrowserHandoffs: Bool) {}
    func scrubBrowserText(_ text: String) -> String { VaultSetupText.scrub(CredentialText.scrub(text)) }
    func noteVaultValues(_ values: [String?]) {}
    func allowsAgentDownload(from address: String?, fileName: String, sessionID: UUID) async -> Bool { true }
    func unreadCallContext(for localSessionID: UUID) -> TaskCallContext? { nil }
    func callsWereRead(_ context: TaskCallContext) {}
    func taskRemoved(_ localSessionID: UUID, discarded: Bool) {}
    func stopBotsForQuit() async {}
}

enum AgentToolPreference {
    static let browserToolsKey = "YardletAgentBrowserTools"

    static func isEnabled(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: browserToolsKey) as? Bool ?? true
    }
}

enum ClaudeAIConnectorPreference {
    static let key = "YardletClaudeAIConnectors"
    static let environmentVariable = "ENABLE_CLAUDEAI_MCP_SERVERS"

    static func isEnabled(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? false
    }
}

extension ToolJSON {
    init(_ value: JSONValue) {
        switch value {
        case .object(let object): self = .object(object.mapValues(ToolJSON.init))
        case .array(let array): self = .array(array.map(ToolJSON.init))
        case .string(let string): self = .string(string)
        case .integer(let integer): self = .integer(integer)
        case .number(let number): self = .number(number)
        case .bool(let bool): self = .bool(bool)
        case .null: self = .null
        }
    }
}

extension JSONValue {
    init(_ value: ToolJSON) {
        switch value {
        case .object(let object): self = .object(object.mapValues(JSONValue.init))
        case .array(let array): self = .array(array.map(JSONValue.init))
        case .string(let string): self = .string(string)
        case .integer(let integer): self = .integer(integer)
        case .number(let number): self = .number(number)
        case .bool(let bool): self = .bool(bool)
        case .null: self = .null
        }
    }
}
