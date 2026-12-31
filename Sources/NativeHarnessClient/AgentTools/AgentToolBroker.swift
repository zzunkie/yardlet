import Foundation
import YardletAgentTools

struct ConnectorToolContext: Equatable, Sendable {
    var taskID: UUID?
    var scope: ConnectorTaskScope?
    var workspaceRoots: [URL] = []
}

@MainActor
protocol ConnectorToolProviding: AnyObject {
    var offersTools: Bool { get }
    func connectorTools(for context: ConnectorToolContext) async -> [ToolJSON]
    func botDraftAccounts(for context: ConnectorToolContext, kind: BotAccessKind) -> [String]
    func waitForBotTools(for context: ConnectorToolContext) async
    func botMailChannel(for context: ConnectorToolContext, account: String) -> BotMailChannel?
    func botInviter(for context: ConnectorToolContext, account: String) -> (any BotInviteSending)?
    func callConnectorTool(named name: String, arguments: ToolJSON, for context: ConnectorToolContext) async -> AgentToolResult?
    func googleWorkspaceToolNames(for context: ConnectorToolContext) -> [String]
    func readOnlyToolNames(for context: ConnectorToolContext) -> [String]
    func serviceNames(for context: ConnectorToolContext) -> [String]
    func connectorToolFacts(named name: String, for context: ConnectorToolContext) -> ConnectorToolFacts?
}

struct ConnectorToolFacts: Equatable, Sendable {
    var service: String
    var title: String
    var readOnly: Bool
    var account: String? = nil
    var usesGoogleWorkspaceMCP = false
}

extension ConnectorToolProviding {
    func botDraftAccounts(for context: ConnectorToolContext, kind: BotAccessKind) -> [String] { [] }
    func waitForBotTools(for context: ConnectorToolContext) async {}
    func botMailChannel(for context: ConnectorToolContext, account: String) -> BotMailChannel? { nil }
    func botInviter(for context: ConnectorToolContext, account: String) -> (any BotInviteSending)? { nil }
    func googleWorkspaceToolNames(for context: ConnectorToolContext) -> [String] { [] }
    func readOnlyToolNames(for context: ConnectorToolContext) -> [String] { [] }
    func serviceNames(for context: ConnectorToolContext) -> [String] { [] }
    func connectorToolFacts(named name: String, for context: ConnectorToolContext) -> ConnectorToolFacts? { nil }
}

@MainActor
protocol TaskSuggestionToolHandling: AnyObject {
    func callTaskSuggestionTool(named name: String, arguments: ToolJSON, sessionID: UUID) async -> AgentToolResult
}

@MainActor
protocol SimulatorToolHandling: AnyObject {
    var simulatorSwitchIsOn: Bool { get }
    var simulatorPlatformIsUsable: Bool { get }
    func callSimulatorTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult
}

@MainActor
protocol ComputerUseToolHandling: AnyObject {
    var computerUseSwitchIsOn: Bool { get }
    func callComputerUseTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult
    func taskRemoved(_ task: UUID)
}

@MainActor
protocol SessionToolHandling: AnyObject {
    func callSessionTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult
    func allowsBrowserFile(_ path: String, callerID: UUID) async -> Bool
    func sessionToolSender(_ callerID: UUID) -> (taskID: String, title: String)?
}

extension SessionToolHandling {
    func sessionToolSender(_ callerID: UUID) -> (taskID: String, title: String)? { nil }
}

struct AgentToolCallerPolicy: Equatable, Sendable {
    var hostTaskID: UUID
    var readOnly: Bool
    var asksPerson: Bool
    var harnessAsksBeforeDirectCalls: Bool
}

@MainActor
protocol AgentToolApprovalHandling: AnyObject {
    func agentToolPolicy(callerID: UUID) -> AgentToolCallerPolicy?
    func askPerson(title: String, detail: String, callerID: UUID) async -> Bool
    func askPerson(title: String, detail: String, actions: [PermissionRequestAction], callerID: UUID) async -> String?
    func askPersonOutsideCall(title: String, detail: String, callerID: UUID) async -> Bool
    func taskListens(on port: Int, callerID: UUID) async -> Bool
    func callDeadline(callerID: UUID) -> ContinuousClock.Instant?
}

extension AgentToolApprovalHandling {
    func askPerson(title: String, detail: String, actions: [PermissionRequestAction], callerID: UUID) async -> String? {
        guard await askPerson(title: title, detail: detail, callerID: callerID) else { return nil }
        return PermissionActionPreference.preferred(from: actions, decision: .allow)?.id
    }

    func askPersonOutsideCall(title: String, detail: String, callerID: UUID) async -> Bool {
        await askPerson(title: title, detail: detail, callerID: callerID)
    }

    func taskListens(on port: Int, callerID: UUID) async -> Bool { false }

    func callDeadline(callerID: UUID) -> ContinuousClock.Instant? { nil }
}

enum AgentToolCallOrigin: Equatable, Sendable {
    case direct
    case wrapped
}

@MainActor
protocol ScheduleToolHandling: AnyObject {
    func callScheduleTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult
}

@MainActor
final class AgentToolBroker: AgentToolLaunchProviding {
    struct Environment {
        var executableURL: URL?
        var endpoint: String
        var privateDirectory: URL
        var isEnabled: @MainActor () -> Bool = { AgentToolPreference.isEnabled() }
    }

    let environment: Environment
    let tools: BrowserAgentTools
    private(set) var tokens: [UUID: String] = [:]
    private var workspaceRoots: [UUID: [URL]] = [:]
    private var browserToolsByTask: [UUID: Bool] = [:]
    private var simulatorToolsByTask: [UUID: Bool] = [:]
    private var computerUseByTask: [UUID: Bool] = [:]
    var claudeAllowedConnectorTools: [UUID: Set<String>] = [:]
    var connectorScopes: [UUID: ConnectorTaskScope] = [:]
    var connectors: (any ConnectorToolProviding)?
    weak var suggestions: (any TaskSuggestionToolHandling)?
    weak var sessions: (any SessionToolHandling)?
    var sharesTerminal: @MainActor () -> Bool = { TerminalSharingPreference.isOn() }
    var codeModeSetting: @MainActor () -> CodeModePreference.Mode = { CodeModePreference.mode() }
    var showsWidgets = true
    weak var schedules: (any ScheduleToolHandling)?
    var bots: (any BotToolHandling)?
    weak var botMessaging: (any BotMessaging)?
    private(set) var botSessions: [UUID: String] = [:]
    weak var approvals: (any AgentToolApprovalHandling)?
    var approvedReadServices: [UUID: Set<String>] = [:]
    var pendingReadApprovals: [String: PendingReadApproval] = [:]
    var allowedSites: [UUID: Set<BrowserSite>] = [:]
    var allowedDownloadSites: [UUID: Set<BrowserSite>] = [:]
    var allowedBrowserActions: Set<UUID> = []
    var allowedSimulatorActions: Set<UUID> = []
    var pendingDownloadApprovals: [String: PendingReadApproval] = [:]
    weak var simulators: (any SimulatorToolHandling)?
    weak var computerUse: (any ComputerUseToolHandling)?
    var renderWidget: (@MainActor (_ code: String) async -> WidgetRender?)?
    var vault: VaultCenter? {
        didSet {
            tools.vault = vault
            vault?.onTurnedOff = { [weak tools] in Task { await tools?.disarmAllPasskeys() } }
        }
    }
    weak var handoffs: (any BrowserHandoffPresenting)? {
        didSet { tools.handoffs = handoffs }
    }
    var startEndpoint: @MainActor () throws -> Void = {}
    var callerProcessCheck: (@MainActor (_ session: UUID, _ process: Int32?) -> Bool)?
    var isTaskInTurn: @MainActor (UUID) -> Bool = { _ in false }
    var toolListWatchHold: Duration = AgentToolListWatching.hold
    var toolListSettleDelay: Duration = .milliseconds(300)

    private struct ToolListWatch {
        let fingerprint: String?
        let continuation: CheckedContinuation<AgentToolListWatchReply, Never>
        let expiry: Task<Void, Never>
    }
    private var toolListWatches: [UUID: [UUID: ToolListWatch]] = [:]
    private var releasedTokens: [String: UUID] = [:]
    private var releasedTokenOrder: [String] = []
    private static let maximumReleasedTokens = 512
    private var pendingToolListCheck: Task<Void, Never>?

    init(environment: Environment, tools: BrowserAgentTools) {
        self.environment = environment
        self.tools = tools
        tools.workspaceRoots = { [weak self] in self?.workspaceRoots[$0] ?? [] }
        tools.uploadFolder = environment.privateDirectory.appending(path: "uploads", directoryHint: .isDirectory)
        tools.allowsFileOutsideFolders = { [weak self] session, path in
            await self?.sessions?.allowsBrowserFile(path, callerID: session) ?? false
        }
        tools.allowsNavigation = { [weak self] session, address, redirectedFrom in
            await self?.allowsNavigation(to: address, redirectedFrom: redirectedFrom, sessionID: session) ?? false
        }
        tools.keepsToPublicWeb = { [weak self] session in self?.botSessions[session] != nil }
    }

    func agentToolServer(for localSessionID: UUID, workspaceRoots roots: [URL],
                         connectorScope: ConnectorTaskScope?) -> AgentToolServerLaunch? {
        let browserTools = environment.isEnabled()
        let simulatorTools = simulators?.simulatorSwitchIsOn ?? false
        let computerUseTools = computerUse?.computerUseSwitchIsOn ?? false
        guard browserTools || simulatorTools || computerUseTools || suggestions != nil || sessions != nil || schedules != nil
                || connectors?.offersTools == true,
              let executable = environment.executableURL,
              ExecutableLookup.current.isProgram(executable)
        else { return nil }
        do {
            try startEndpoint()
        } catch {
            return nil
        }
        let token = tokens[localSessionID] ?? Self.newToken()
        tokens[localSessionID] = token
        workspaceRoots[localSessionID] = roots
        browserToolsByTask[localSessionID] = browserTools
        simulatorToolsByTask[localSessionID] = simulatorTools
        computerUseByTask[localSessionID] = computerUseTools
        connectorScopes[localSessionID] = connectorScope
        var launchEnvironment = [
            AgentToolEnvironment.endpoint: environment.endpoint,
            AgentToolEnvironment.token: token,
            AgentToolEnvironment.session: localSessionID.uuidString,
            AgentToolEnvironment.appProcess: String(ProcessInfo.processInfo.processIdentifier)
        ]
        if CodeModePreference.isOn(codeModeSetting(), harness: connectorScope?.harness) {
            launchEnvironment[AgentToolEnvironment.codeModeHint] = "1"
        }
        if computerUseTools {
            launchEnvironment[AgentToolEnvironment.computerUseHint] = "1"
        }
        if connectorScope?.harness != .antigravityCLI {
            let services = connectors?.serviceNames(for: connectorContext(localSessionID)) ?? []
            if !services.isEmpty { launchEnvironment[AgentToolEnvironment.services] = services.joined(separator: "\n") }
        }
        var allowed: [String] = []
        var seen: Set<String> = []
        if connectorScope?.harness == .claudeCode, let connectors {
            let context = connectorContext(localSessionID)
            for name in connectors.googleWorkspaceToolNames(for: context) + connectors.readOnlyToolNames(for: context)
            where Self.ownDefinition(named: name) == nil && seen.insert(name).inserted {
                allowed.append(name)
            }
        }
        claudeAllowedConnectorTools[localSessionID] = allowed.isEmpty ? nil : Set(allowed)
        if computerUseTools {
            allowed += ComputerUseToolCatalog.tools.filter(\.readOnly).map(\.name)
        }
        return AgentToolServerLaunch(
            command: executable.nativePath,
            environment: launchEnvironment,
            privateDirectory: environment.privateDirectory,
            leftOutServerURLs: connectorScope?.leftOutNativeServers.map(\.url) ?? [],
            additionalClaudeAllowedToolNames: allowed
        )
    }

    func agentToolServer(forBot botID: String, localSessionID: UUID,
                         harness: HarnessKind = .claudeCode) async -> AgentToolServerLaunch? {
        guard bots != nil, let executable = environment.executableURL, ExecutableLookup.current.isProgram(executable)
        else { return nil }
        do {
            try startEndpoint()
        } catch {
            return nil
        }
        guard let (token, allowed) = await registerBotSession(botID, localSessionID: localSessionID, harness: harness)
        else { return nil }
        return AgentToolServerLaunch(
            command: executable.nativePath,
            environment: [
                AgentToolEnvironment.endpoint: environment.endpoint,
                AgentToolEnvironment.token: token,
                AgentToolEnvironment.session: localSessionID.uuidString,
                AgentToolEnvironment.appProcess: String(ProcessInfo.processInfo.processIdentifier)
            ],
            privateDirectory: environment.privateDirectory,
            additionalClaudeAllowedToolNames: allowed
        )
    }

    func botTextTools(forBot botID: String, localSessionID: UUID, harness: HarnessKind) async -> BotTextTools? {
        guard bots != nil, let (token, _) = await registerBotSession(botID, localSessionID: localSessionID,
                                                                       harness: harness) else { return nil }
        let tools = await botTools(for: localSessionID, botID: botID)
        let session = localSessionID.uuidString
        return BotTextTools(tools: tools) { [weak self] tool, arguments in
            await self?.handle(AgentToolCall(token: token, session: session, tool: tool, arguments: arguments))
                ?? .failure("Yardlet's tools are not running.", .unreachable, retry: .later)
        }
    }

    private func registerBotSession(_ botID: String, localSessionID: UUID,
                                    harness: HarnessKind) async -> (token: String, allowed: [String])? {
        let token = tokens[localSessionID] ?? Self.newToken()
        tokens[localSessionID] = token
        botSessions[localSessionID] = botID
        BrowserTaskProfiles.alwaysTemporary.insert(localSessionID)
        connectorScopes[localSessionID] = ConnectorTaskScope(harness: harness)
        let allowed = await botAllowedToolNames(botID: botID, sessionID: localSessionID)
        guard botSessions[localSessionID] == botID else { return nil }
        return (token, allowed)
    }

    func noteVaultValues(_ values: [String?]) {
        values.forEach { tools.vaultScrub.add($0) }
    }

    var vaultValues: VaultScrubList { tools.vaultScrub }

    func scrubPageText(_ text: String) -> String {
        tools.scrub(text)
    }

    var hidesCredentials: Bool { tools.hidesCredentials }

    func carriesVaultValue(_ text: String) -> Bool {
        tools.vaultScrub.carries(text)
    }

    func releaseAgentTools(for localSessionID: UUID) {
        if let token = tokens.removeValue(forKey: localSessionID) {
            recordReleasedToken(token, for: localSessionID)
        }
        for name in [AgentToolServerLaunch.piExtensionName(for: localSessionID),
                     AgentToolServerLaunch.instructionsName(for: localSessionID)] {
            try? FileManager.default.removeItem(at: environment.privateDirectory.appending(path: name))
        }
        for id in Array((toolListWatches[localSessionID] ?? [:]).keys) {
            finishToolListWatch(id, of: localSessionID, reply: AgentToolListWatchReply(changed: false, released: true))
        }
        workspaceRoots.removeValue(forKey: localSessionID)
        botSessions.removeValue(forKey: localSessionID)
        BrowserTaskProfiles.alwaysTemporary.remove(localSessionID)
        browserToolsByTask.removeValue(forKey: localSessionID)
        simulatorToolsByTask.removeValue(forKey: localSessionID)
        computerUseByTask.removeValue(forKey: localSessionID)
        computerUse?.taskRemoved(localSessionID)
        connectorScopes.removeValue(forKey: localSessionID)
        claudeAllowedConnectorTools.removeValue(forKey: localSessionID)
        approvedReadServices.removeValue(forKey: localSessionID)
        let prefix = localSessionID.uuidString + "|"
        for key in pendingReadApprovals.keys.filter({ $0.hasPrefix(prefix) }) {
            pendingReadApprovals.removeValue(forKey: key)?.answer.cancel()
        }
        for key in pendingDownloadApprovals.keys.filter({ $0.hasPrefix(prefix) }) {
            pendingDownloadApprovals.removeValue(forKey: key)?.answer.cancel()
        }
        allowedSites.removeValue(forKey: localSessionID)
        allowedDownloadSites.removeValue(forKey: localSessionID)
        allowedBrowserActions.remove(localSessionID)
        allowedSimulatorActions.remove(localSessionID)
        tools.closeTab(for: localSessionID)
    }

    private func recordReleasedToken(_ token: String, for sessionID: UUID) {
        if releasedTokens[token] == nil {
            releasedTokenOrder.append(token)
            if releasedTokenOrder.count > Self.maximumReleasedTokens {
                let evicted = releasedTokenOrder.removeFirst()
                releasedTokens.removeValue(forKey: evicted)
            }
        }
        releasedTokens[token] = sessionID
    }

    func agentToolServer(for localSessionID: UUID, workspaceRoots roots: [URL]) -> AgentToolServerLaunch? {
        agentToolServer(for: localSessionID, workspaceRoots: roots, connectorScope: nil)
    }

    func connectorScope(for localSessionID: UUID) -> ConnectorTaskScope? {
        connectorScopes[localSessionID]
    }

    func connectorContext(_ sessionID: UUID) -> ConnectorToolContext {
        ConnectorToolContext(taskID: sessionID, scope: connectorScopes[sessionID],
                             workspaceRoots: workspaceRoots[sessionID] ?? [])
    }

    func handle(_ call: AgentToolCall) async -> AgentToolResult {
        await handle(call, origin: .direct)
    }

    private func handle(_ call: AgentToolCall, origin: AgentToolCallOrigin) async -> AgentToolResult {
        let record = ApprovalWait.Record()
        let result = await ApprovalWait.$record.withValue(record) { await run(call, origin: origin) }
        guard result.isError, let unanswered = record.unanswered else { return result }
        return Self.unanswered(call.tool, unanswered)
    }

    private func run(_ call: AgentToolCall, origin: AgentToolCallOrigin) async -> AgentToolResult {
        guard let sessionID = authorizedSession(call) else { return Self.unrecognizedToken }
        if let botID = botSessions[sessionID] { return await runBotSessionTool(call, botID: botID, sessionID: sessionID) }
        if CodeModeToolCatalog.allToolNames.contains(call.tool),
           !codeModeIsOn(for: sessionID) {
            return .failure("MCP Code Mode is off for this task. It is set in Yardlet's Settings → General → Tasks.",
                            .refused, retry: .no)
        }
        if Self.compactGatewayToolNames.contains(call.tool),
           !usesCompactToolSurface(for: sessionID) || codeModeIsOn(for: sessionID) {
            return await unknownTool(call.tool, for: sessionID)
        }
        if origin == .wrapped, call.tool == TaskSuggestionToolCatalog.spawnTask || call.tool == WidgetToolCatalog.showWidget {
            return .failure("\(call.tool) must be called directly to appear in the conversation.",
                            .invalidArguments, retry: .withChanges)
        }
        if let definition = Self.ownDefinition(named: call.tool),
           let failure = AgentToolArgumentCheck.failure(tool: call.tool, arguments: call.arguments,
                                                        schema: definition.inputSchema) {
            return failure
        }
        var navigationPass: Set<String> = []
        if Self.ownDefinition(named: call.tool) != nil,
           let refusal = await approvalRefusal(tool: call.tool, arguments: call.arguments, sessionID: sessionID,
                                               origin: origin, navigationPass: &navigationPass) {
            return refusal
        }
        if AgentToolCatalog.definition(named: call.tool) != nil {
            guard browserToolsByTask[sessionID] != false else {
                return .error("The browser tools were off in Yardlet's settings when this task started. Turn them "
                    + "on in Yardlet Settings → General, then start or resume the task.")
            }
            let pass = navigationPass
            return await BrowserNavigationPass.$allowed.withValue(pass) {
                await tools.run(tool: call.tool, arguments: JSONValue(call.arguments), sessionID: sessionID)
            }
        }
        if VaultToolCatalog.definition(named: call.tool) != nil {
            guard browserToolsByTask[sessionID] != false, vault?.offersTool == true else {
                return .error("Yardlet's password manager is off or empty, so nothing was filled.")
            }
            return await tools.run(tool: call.tool, arguments: JSONValue(call.arguments), sessionID: sessionID)
        }
        if TaskSuggestionToolCatalog.definition(named: call.tool) != nil, let suggestions {
            return await suggestions.callTaskSuggestionTool(named: call.tool, arguments: call.arguments, sessionID: sessionID)
        }
        if WidgetToolCatalog.definition(named: call.tool) != nil, offersWidget(to: sessionID) {
            return await hidingCredentials(showWidget(call.arguments))
        }
        if let routed = await routeTaskMessage(call, sessionID: sessionID) { return await hidingCredentials(routed) }
        if SessionToolCatalog.definition(named: call.tool) != nil || SettingsToolCatalog.definition(named: call.tool) != nil,
           let sessions {
            return await hidingCredentials(sessions.callSessionTool(named: call.tool, arguments: call.arguments,
                                                                    callerID: sessionID))
        }
        if TerminalToolCatalog.definition(named: call.tool) != nil, let sessions {
            guard sharesTerminal() else {
                return .error("The person stopped sharing the terminal in Yardlet's settings, so it was not read.")
            }
            return await hidingCredentials(sessions.callSessionTool(named: call.tool, arguments: call.arguments,
                                                                    callerID: sessionID))
        }
        if ScheduleToolCatalog.definition(named: call.tool) != nil, let schedules {
            return await schedules.callScheduleTool(named: call.tool, arguments: call.arguments, callerID: sessionID)
        }
        if SimulatorToolCatalog.definition(named: call.tool) != nil, let simulators {
            guard simulatorToolsByTask[sessionID] == true else {
                return Self.simulatorFeatureOff
            }
            return await simulators.callSimulatorTool(named: call.tool, arguments: call.arguments, callerID: sessionID)
        }
        if ComputerUseToolCatalog.definition(named: call.tool) != nil, let computerUse {
            guard offersComputerUse(to: sessionID) else { return Self.computerUseOff }
            return await computerUse.callComputerUseTool(named: call.tool, arguments: call.arguments,
                                                         callerID: sessionID)
        }
        switch call.tool {
        case SimulatorGatewayToolCatalog.listTools, SimulatorGatewayToolCatalog.callTool:
            guard simulatorToolsByTask[sessionID] == true, let simulators else { return Self.simulatorFeatureOff }
            if call.tool == SimulatorGatewayToolCatalog.listTools {
                guard simulators.simulatorPlatformIsUsable else {
                    return .text("No usable simulator or Android platform is available right now.")
                }
                return SimulatorGatewayToolCatalog.formatList(tool: call.arguments["tool"]?.stringValue)
            }
            return await handleSingleToolCall(call, for: sessionID)
        case ConnectorGatewayToolCatalog.listTools:
            return await listConnectorTools(call, for: sessionID)
        case ConnectorGatewayToolCatalog.callTool, CodeModeToolCatalog.callTool:
            return await handleSingleToolCall(call, for: sessionID)
        default:
            break
        }
        if CodeModeToolCatalog.allToolNames.contains(call.tool) {
            return await handleCodeMode(call, for: sessionID)
        }
        if let result = await dispatchConnector(call, for: sessionID, origin: origin) { return result }
        return await unknownTool(call.tool, for: sessionID)
    }

    private func dispatchConnector(_ call: AgentToolCall, for sessionID: UUID,
                                   origin: AgentToolCallOrigin) async -> AgentToolResult? {
        if let refusal = await connectorApprovalRefusal(tool: call.tool, sessionID: sessionID, origin: origin,
                                                        arguments: call.arguments) {
            return refusal
        }
        return await connectors?.callConnectorTool(named: call.tool, arguments: call.arguments,
                                                   for: connectorContext(sessionID))
    }

    private static let simulatorFeatureOff = AgentToolResult.failure(
        "The Simulator feature was off in Yardlet's settings when this task started. The person "
            + "can turn it on in Settings → General → Simulator; the tools come once the task starts or resumes.",
        .refused, retry: .no
    )

    private static let computerUseOff = AgentToolResult.failure(
        "Computer Use was off in Yardlet's settings when this task started, or was turned off since. The person can "
            + "turn it on in Settings → General → Computer Use; the tools come once the task starts or resumes.",
        .refused, retry: .no
    )

    private func offersComputerUse(to sessionID: UUID) -> Bool {
        computerUseByTask[sessionID] == true && computerUse?.computerUseSwitchIsOn == true
    }

    nonisolated static let compactGatewayToolNames: Set<String> = [
        ConnectorGatewayToolCatalog.listTools, ConnectorGatewayToolCatalog.callTool,
        SimulatorGatewayToolCatalog.listTools, SimulatorGatewayToolCatalog.callTool
    ]

    private func listConnectorTools(_ call: AgentToolCall, for sessionID: UUID) async -> AgentToolResult {
        let connectorTools = await filteredConnectorTools(for: sessionID)
        let service = call.arguments["service"]?.stringValue
        let query = call.arguments["query"]?.stringValue
        let exactTool = call.arguments["tool"]?.stringValue
        return await Task.detached(priority: .userInitiated) {
            ConnectorGatewayToolCatalog.formatList(tools: connectorTools, service: service, query: query,
                                                   exactTool: exactTool)
        }.value
    }

    private func handleCodeMode(_ call: AgentToolCall, for sessionID: UUID) async -> AgentToolResult {
        if call.tool == CodeModeToolCatalog.searchTools {
            let all = await searchableToolsForCodeMode(for: sessionID)
            let query = call.arguments["query"]?.stringValue
            let category = call.arguments["category"]?.stringValue
            let exactTool = call.arguments["tool"]?.stringValue
            return await Task.detached(priority: .userInitiated) {
                CodeModeToolCatalog.formatSearch(tools: all, query: query, category: category, exactTool: exactTool)
            }.value
        }
        let code = call.arguments["code"]?.stringValue ?? ""
        let timeoutSeconds: Double? = switch call.arguments["timeoutSeconds"] {
        case let .number(value): value
        case let .integer(value): Double(value)
        default: nil
        }
        let session = call.session
        let token = call.token
        let started = ApprovalWait.callStarted ?? .now
        let latestEnd = ApprovalWait.$callStarted.withValue(started) { approvals?.callDeadline(callerID: sessionID) }
        let result = await CodeModeRunner.run(code: code, timeoutSeconds: timeoutSeconds,
                                              latestEnd: latestEnd.map { $0 + .seconds(2) }) { [weak self] tool, arguments in
            guard let self else {
                return .failure("Yardlet tool broker is no longer available.", .unreachable, retry: .no)
            }
            if tool == CodeModeToolCatalog.callTool
                || tool == SimulatorGatewayToolCatalog.callTool
                || tool == ConnectorGatewayToolCatalog.callTool {
                return .failure("\(tool) is a gate tool and cannot be called inside \(CodeModeToolCatalog.runScript).",
                                .invalidArguments, retry: .withChanges)
            }
            let innerCall = AgentToolCall(token: token, session: session, tool: tool, arguments: arguments)
            return await ApprovalWait.$callStarted.withValue(started) { await self.handle(innerCall, origin: .wrapped) }
        }
        return await hidingCredentials(result)
    }

    private func handleSingleToolCall(_ call: AgentToolCall, for sessionID: UUID) async -> AgentToolResult {
        let name = (call.arguments["tool"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return .failure("\(call.tool) requires a non-empty tool name.", .invalidArguments, retry: .withChanges)
        }
        let arguments = call.arguments["arguments"] ?? .null
        guard arguments == .null || arguments.objectValue != nil else {
            return .failure("\(call.tool) arguments must be a JSON object.", .invalidArguments, retry: .withChanges)
        }
        let inner = AgentToolCall(token: call.token, session: call.session, tool: name,
                                  arguments: arguments == .null ? .object([:]) : arguments)
        switch call.tool {
        case ConnectorGatewayToolCatalog.callTool:
            guard Self.ownDefinition(named: name) == nil, !CodeModeToolCatalog.allToolNames.contains(name) else {
                return .failure("\(name) is not a connector tool.", .invalidArguments, retry: .withChanges)
            }
            if let result = await dispatchConnector(inner, for: sessionID, origin: .wrapped) { return result }
            return await unknownConnectorTool(name, for: sessionID)
        case SimulatorGatewayToolCatalog.callTool:
            guard SimulatorToolCatalog.definition(named: name) != nil else {
                return SimulatorGatewayToolCatalog.unknownTool(name)
            }
        default:
            if CodeModeToolCatalog.allToolNames.contains(name) || Self.compactGatewayToolNames.contains(name) {
                return .failure("\(name) is a gate tool and cannot be called through \(call.tool).",
                                .invalidArguments, retry: .withChanges)
            }
        }
        return await handle(inner, origin: .wrapped)
    }

    private func searchableToolsForCodeMode(for sessionID: UUID) async -> [ToolJSON] {
        let browserOn = browserToolsByTask[sessionID] != false
        let browserDefinitions = browserOn ? AgentToolCatalog.browserTools : []
        let vaultDefinitions = browserOn && vault?.offersTool == true ? [VaultToolCatalog.tool] : []
        let simulatorUsable = simulatorToolsByTask[sessionID] == true && simulators?.simulatorPlatformIsUsable == true
        let simulatorDefinitions = simulatorUsable ? SimulatorToolCatalog.tools : []
        let computerUseDefinitions = offersComputerUse(to: sessionID) ? ComputerUseToolCatalog.tools : []
        let suggestionDefinitions = suggestions == nil
            ? []
            : TaskSuggestionToolCatalog.tools.filter { $0.name != TaskSuggestionToolCatalog.spawnTask }
        let sessionDefinitions = sessions == nil ? [] : (SessionToolCatalog.tools + SettingsToolCatalog.tools)
        let terminalDefinitions = sessions != nil && sharesTerminal() ? [TerminalToolCatalog.tool] : []
        let scheduleDefinitions = schedules == nil ? [] : ScheduleToolCatalog.tools
        let core = (browserDefinitions + vaultDefinitions + simulatorDefinitions + computerUseDefinitions
            + suggestionDefinitions
            + sessionDefinitions + terminalDefinitions + scheduleDefinitions).map(\.json)
        let connectorTools = await filteredConnectorTools(for: sessionID)
        return core + connectorTools
    }

    private func hidingCredentials(_ result: AgentToolResult) async -> AgentToolResult {
        guard vault?.hidesCredentials ?? true else { return result }
        return await Self.hidingCredentials(in: result)
    }

    @concurrent private static func hidingCredentials(in result: AgentToolResult) async -> AgentToolResult {
        var hidden = result
        hidden.content = result.content.map { content in
            switch content {
            case let .text(text):
                return .text(CredentialText.scrub(text))
            case let .json(value):
                return .json(scrubJSON(value))
            case .image:
                return content
            }
        }
        if let structured = result.structuredContent {
            hidden.structuredContent = scrubJSON(structured)
        }
        return hidden
    }

    private nonisolated static func scrubJSON(_ value: ToolJSON) -> ToolJSON {
        switch value {
        case let .string(text):
            return .string(CredentialText.scrub(text))
        case let .array(items):
            return .array(items.map(scrubJSON))
        case let .object(map):
            return .object(map.mapValues(scrubJSON))
        case .integer, .number, .bool, .null:
            return value
        }
    }

    nonisolated static var ownToolNames: Dictionary<String, AgentToolDefinition>.Keys { ownDefinitionsByName.keys }

    nonisolated private static let ownDefinitionsByName: [String: AgentToolDefinition] = {
        var map: [String: AgentToolDefinition] = [:]
        let catalogs: [[AgentToolDefinition]] = [
            AgentToolCatalog.browserTools,
            [VaultToolCatalog.tool],
            TaskSuggestionToolCatalog.tools,
            SessionToolCatalog.tools,
            [SessionToolCatalog.dotsTool],
            [TerminalToolCatalog.tool],
            SettingsToolCatalog.tools,
            ScheduleToolCatalog.tools,
            SimulatorToolCatalog.tools,
            SimulatorGatewayToolCatalog.tools,
            ComputerUseToolCatalog.tools,
            [WidgetToolCatalog.tool],
            ConnectorGatewayToolCatalog.staticTools,
            CodeModeToolCatalog.tools
        ]
        for catalog in catalogs {
            for definition in catalog {
                map[definition.name] = definition
            }
        }
        return map
    }()

    nonisolated static func ownDefinition(named name: String) -> AgentToolDefinition? {
        ownDefinitionsByName[name]
    }

    private func offersWidget(to sessionID: UUID) -> Bool {
        showsWidgets && suggestions != nil && connectorScopes[sessionID]?.harness != .codex
    }

    private func showWidget(_ arguments: ToolJSON) async -> AgentToolResult {
        let code = arguments[WidgetToolCatalog.widgetCode]?.stringValue ?? ""
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure("widget_code is empty.", .invalidArguments, retry: .withChanges)
        }
        guard code.utf8.count <= WidgetToolCatalog.maximumCodeLength else {
            return .failure("widget_code is \(code.utf8.count) bytes; the limit is 1 MB. Draw less, or load a library "
                + "from a CDN instead of inlining it.", .invalidArguments, retry: .withChanges)
        }
        guard let renderWidget else { return .text(WidgetToolCatalog.result) }
        return WidgetToolCatalog.result(rendered: await renderWidget(code))
    }

    private func unknownTool(_ name: String, for sessionID: UUID) async -> AgentToolResult {
        if codeModeIsOn(for: sessionID) {
            let searchable = await searchableToolsForCodeMode(for: sessionID)
            let names = searchable.compactMap { $0["name"]?.stringValue }
            let family = AgentToolNames.family(of: name, in: names)
            let message = family.isEmpty
                ? "No Yardlet tool named \(name). Call \(CodeModeToolCatalog.searchTools) to discover available tools, "
                    + "then \(CodeModeToolCatalog.callTool) to invoke one."
                : "No Yardlet tool named \(name). Similar tools: \(AgentToolNames.listed(family)). "
                    + "Call \(CodeModeToolCatalog.callTool) to invoke one."
            return .failure(message, .unknownTool, retry: .withChanges,
                            details: ["tool": .string(name), "similar": .array(family.map(ToolJSON.string))])
        }
        let family = AgentToolNames.family(of: name, in: await tools(for: sessionID).compactMap { $0["name"]?.stringValue })
        let message = family.isEmpty
            ? "This task has no Yardlet tool named \(name); its Yardlet tools are the ones its harness lists."
            : "This task has no Yardlet tool named \(name). Its tools of that kind: \(AgentToolNames.listed(family))."
        return .failure(message, .unknownTool, retry: .withChanges,
                        details: ["tool": .string(name), "similar": .array(family.map(ToolJSON.string))])
    }

    private func unknownConnectorTool(_ name: String, for sessionID: UUID) async -> AgentToolResult {
        let names = await filteredConnectorTools(for: sessionID).compactMap { $0["name"]?.stringValue }
        let family = AgentToolNames.family(of: name, in: names)
        let message = family.isEmpty
            ? "This task has no connected connector tool named \(name). Call \(ConnectorGatewayToolCatalog.listTools) to list available tools."
            : "This task has no connected connector tool named \(name). Its tools of that kind: \(AgentToolNames.listed(family))."
        return .failure(message, .unknownTool, retry: .withChanges,
                        details: ["tool": .string(name), "similar": .array(family.map(ToolJSON.string))])
    }

    private func codeModeIsOn(for sessionID: UUID) -> Bool {
        CodeModePreference.isOn(codeModeSetting(), harness: connectorScopes[sessionID]?.harness)
    }

    private func usesCompactToolSurface(for sessionID: UUID) -> Bool {
        connectorScopes[sessionID]?.harness == .antigravityCLI
    }

    static let ownReservedNames: Set<String> = {
        var names = CodeModeToolCatalog.allToolNames
        let catalogs: [[AgentToolDefinition]] = [
            TaskSuggestionToolCatalog.tools,
            SessionToolCatalog.tools,
            [SessionToolCatalog.dotsTool],
            SettingsToolCatalog.tools,
            ScheduleToolCatalog.tools,
            SimulatorToolCatalog.tools,
            SimulatorGatewayToolCatalog.tools,
            ComputerUseToolCatalog.tools,
            ConnectorGatewayToolCatalog.staticTools,
            CodeModeToolCatalog.tools,
            BotToolCatalog.tools,
            [VaultToolCatalog.tool, TerminalToolCatalog.tool, WidgetToolCatalog.tool]
        ]
        for catalog in catalogs {
            for definition in catalog {
                names.insert(definition.name)
            }
        }
        return names
    }()

    private func filteredConnectorTools(for sessionID: UUID) async -> [ToolJSON] {
        (await connectors?.connectorTools(for: connectorContext(sessionID)) ?? []).filter {
            !Self.ownReservedNames.contains($0["name"]?.stringValue ?? "")
        }
    }

    func list(_ call: AgentToolCall) async -> AgentToolList? {
        guard let sessionID = authorizedSession(call) else { return nil }
        let tools = await tools(for: sessionID)
        return AgentToolList(tools: tools, fingerprint: await Self.fingerprint(of: tools))
    }

    private nonisolated static func fingerprint(of tools: [ToolJSON]) async -> String {
        await Task.detached(priority: .utility) {
            AgentToolListWatching.fingerprint(of: tools)
        }.value
    }

    private func tools(for sessionID: UUID) async -> [ToolJSON] {
        if let botID = botSessions[sessionID] { return await botTools(for: sessionID, botID: botID) }
        let compact = usesCompactToolSurface(for: sessionID)
        let suggestionDefinitions = suggestions == nil ? [] : TaskSuggestionToolCatalog.tools
        let widgetDefinitions = offersWidget(to: sessionID) ? [WidgetToolCatalog.tool] : []

        let codeMode = codeModeIsOn(for: sessionID)

        if codeMode {
            let spawnOnly = suggestionDefinitions.filter { $0.name == TaskSuggestionToolCatalog.spawnTask }
            let directDefinitions = spawnOnly + widgetDefinitions
            let directTools = compact ? AntigravityCompactTools.compact(directDefinitions) : directDefinitions.map(\.json)
            let gateTools = compact
                ? AntigravityCompactTools.compact(CodeModeToolCatalog.tools)
                : CodeModeToolCatalog.tools.map(\.json)
            return directTools + gateTools
        }

        let browserOn = browserToolsByTask[sessionID] != false
        let browserDefinitions = browserOn ? AgentToolCatalog.browserTools : []
        let vaultDefinitions = browserOn && vault?.offersTool == true ? [VaultToolCatalog.tool] : []
        let simulatorUsable = simulatorToolsByTask[sessionID] == true && simulators?.simulatorPlatformIsUsable == true
        let simulatorDefinitions: [AgentToolDefinition]
        if simulatorUsable {
            simulatorDefinitions = compact ? SimulatorGatewayToolCatalog.tools : SimulatorToolCatalog.tools
        } else {
            simulatorDefinitions = []
        }
        let sessionDefinitions = sessions == nil ? [] : (SessionToolCatalog.tools + SettingsToolCatalog.tools)
        let terminalDefinitions = sessions != nil && sharesTerminal() ? [TerminalToolCatalog.tool] : []
        let scheduleDefinitions = schedules == nil ? [] : ScheduleToolCatalog.tools
        let connectorTools = await filteredConnectorTools(for: sessionID)
        let computerUseDefinitions = offersComputerUse(to: sessionID) ? ComputerUseToolCatalog.tools : []
        let coreDefinitions = browserDefinitions + vaultDefinitions + simulatorDefinitions + computerUseDefinitions
            + suggestionDefinitions + widgetDefinitions + sessionDefinitions + terminalDefinitions + scheduleDefinitions
        let coreTools = compact ? AntigravityCompactTools.compact(coreDefinitions) : coreDefinitions.map(\.json)
        let exposedConnectorTools: [ToolJSON]
        if compact, !connectorTools.isEmpty {
            let services = connectors?.serviceNames(for: connectorContext(sessionID)) ?? []
            exposedConnectorTools = ConnectorGatewayToolCatalog.tools(services: services).map(\.json)
        } else {
            exposedConnectorTools = connectorTools
        }
        return coreTools + exposedConnectorTools
    }

    func watch(_ call: AgentToolCall) async -> AgentToolListWatchReply? {
        if let sessionID = UUID(uuidString: call.session), releasedTokens[call.token] == sessionID {
            return AgentToolListWatchReply(changed: false, released: true)
        }
        guard let sessionID = authorizedSession(call) else { return nil }
        let fingerprint = call.arguments["fingerprint"]?.stringValue
        let id = UUID()
        let hold = toolListWatchHold
        return await withCheckedContinuation { continuation in
            let expiry = Task { [weak self] in
                try? await Task.sleep(for: hold)
                guard !Task.isCancelled else { return }
                self?.finishToolListWatch(id, of: sessionID, reply: AgentToolListWatchReply(changed: false))
            }
            toolListWatches[sessionID, default: [:]][id] = ToolListWatch(
                fingerprint: fingerprint, continuation: continuation, expiry: expiry)
            Task { [weak self] in await self?.tellToolListChanges(to: sessionID) }
        }
    }

    func keepConnectorReadApprovals(for services: Set<String>) {
        let kept = services.union([Self.personalAgentReads])
        for task in approvedReadServices.keys {
            approvedReadServices[task]?.formIntersection(kept)
        }
        for key in pendingReadApprovals.keys {
            let scope = key.split(separator: "|", maxSplits: 1).last.map(String.init)
            if let scope, !kept.contains(scope) {
                pendingReadApprovals.removeValue(forKey: key)?.answer.cancel()
            }
        }
    }

    func toolsMayHaveChanged() {
        pendingToolListCheck?.cancel()
        let delay = toolListSettleDelay
        pendingToolListCheck = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            for sessionID in Array(self.toolListWatches.keys) {
                await self.tellToolListChanges(to: sessionID)
            }
        }
    }

    func scrubBrowserText(_ text: String) -> String { tools.scrubMessage(text) }

    func taskTurnEnded(_ localSessionID: UUID, keepsBrowserHandoffs: Bool) {
        tools.endTurn(localSessionID, keepsHandoffs: keepsBrowserHandoffs)
        Task { [tools] in await tools.endTurnEmulation(localSessionID) }
        guard toolListWatches[localSessionID] != nil else { return }
        Task { [weak self] in await self?.tellToolListChanges(to: localSessionID) }
    }

    private func tellToolListChanges(to sessionID: UUID) async {
        guard toolListWatches[sessionID]?.isEmpty == false, tokens[sessionID] != nil, !isTaskInTurn(sessionID) else { return }
        let current = await Self.fingerprint(of: await tools(for: sessionID))
        guard !isTaskInTurn(sessionID) else { return }
        for (id, watch) in toolListWatches[sessionID] ?? [:] where watch.fingerprint != current {
            finishToolListWatch(id, of: sessionID, reply: AgentToolListWatchReply(changed: true))
        }
    }

    private func finishToolListWatch(_ id: UUID, of sessionID: UUID, reply: AgentToolListWatchReply) {
        guard let watch = toolListWatches[sessionID]?.removeValue(forKey: id) else { return }
        if toolListWatches[sessionID]?.isEmpty == true { toolListWatches.removeValue(forKey: sessionID) }
        watch.expiry.cancel()
        watch.continuation.resume(returning: reply)
    }

    func heldToolListWatchCount(for sessionID: UUID) -> Int {
        toolListWatches[sessionID]?.count ?? 0
    }

    func respond(to body: Data, peer: Int32? = nil) async -> Data {
        guard let call = try? JSONDecoder().decode(AgentToolCall.self, from: body) else {
            return (try? JSONEncoder().encode(AgentToolResult.error("Yardlet could not read this tool call."))) ?? Data()
        }
        if let check = callerProcessCheck, let session = UUID(uuidString: call.session), tokens[session] != nil,
           !check(session, peer) {
            return (try? JSONEncoder().encode(Self.foreignCaller)) ?? Data()
        }
        if call.method == AgentToolCall.watchMethod {
            guard let reply = await watch(call) else { return (try? JSONEncoder().encode(Self.unrecognizedToken)) ?? Data() }
            return (try? JSONEncoder().encode(reply)) ?? Data()
        }
        if call.method == AgentToolCall.listMethod {
            if let sessionID = UUID(uuidString: call.session), releasedTokens[call.token] == sessionID {
                let empty = AgentToolList(tools: [], fingerprint: nil, released: true)
                return (try? JSONEncoder().encode(empty)) ?? Data()
            }
            guard let list = await list(call) else { return (try? JSONEncoder().encode(Self.unrecognizedToken)) ?? Data() }
            return (try? JSONEncoder().encode(list)) ?? Data()
        }
        return (try? JSONEncoder().encode(await handle(call))) ?? Data()
    }

    private func authorizedSession(_ call: AgentToolCall) -> UUID? {
        guard let sessionID = UUID(uuidString: call.session),
              let expected = tokens[sessionID],
              Self.constantTimeEqual(expected, call.token)
        else { return nil }
        return sessionID
    }

    private static let foreignCaller = AgentToolResult.error(
        "Yardlet refused this call: it did not come from the tool server the task's harness started. Start or "
            + "resume the task in Yardlet to use its tools."
    )

    private static let unrecognizedToken = AgentToolResult.error(
        "Yardlet does not recognise this task's tool token. Start or resume the task in Yardlet again to use "
            + "its browser and connector tools."
    )

    static func newToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<4).map { _ in
            let value = generator.next()
            let hex = String(value, radix: 16)
            return String(repeating: "0", count: 16 - hex.count) + hex
        }.joined()
    }

    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
