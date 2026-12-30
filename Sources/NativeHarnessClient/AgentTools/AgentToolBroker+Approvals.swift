import Foundation
import YardletAgentTools

extension AgentToolBroker {
    nonisolated static let changingBrowserTools: Set<String> = Set(AgentToolCatalog.browserTools.filter {
        !$0.readOnly && !AgentToolCatalog.unaskedTools.contains($0.name) && $0.name != AgentToolCatalog.handoff
            && $0.name != AgentToolCatalog.batch && $0.name != AgentToolCatalog.navigate
    }.map(\.name))

    nonisolated static let changingSimulatorTools: Set<String> = Set(SimulatorToolCatalog.tools.filter {
        !$0.readOnly && $0.name != SimulatorToolCatalog.handoff
    }.map(\.name))

    static let readOnlyTaskAlsoRuns: Set<String> = [
        AgentToolCatalog.scroll, AgentToolCatalog.resize, SessionToolCatalog.runAgent, SessionToolCatalog.createTask,
        CodeModeToolCatalog.callTool
    ]

    func approvalRefusal(tool: String, arguments: ToolJSON, sessionID: UUID,
                         origin: AgentToolCallOrigin) async -> AgentToolResult? {
        var pass: Set<String> = []
        return await approvalRefusal(tool: tool, arguments: arguments, sessionID: sessionID, origin: origin,
                                     navigationPass: &pass)
    }

    func approvalRefusal(tool: String, arguments: ToolJSON, sessionID: UUID, origin: AgentToolCallOrigin,
                         navigationPass: inout Set<String>) async -> AgentToolResult? {
        guard let approvals, let policy = approvals.agentToolPolicy(callerID: sessionID) else { return nil }
        let actions = tool == AgentToolCatalog.batch ? Self.batchActions(arguments) : []
        if policy.readOnly {
            if tool == AgentToolCatalog.batch {
                if let action = actions.first(where: { !Self.readOnlyTaskRuns($0.name) }) {
                    return Self.readOnlyRefusal(action.name)
                }
            } else if !Self.readOnlyTaskRuns(tool) {
                return Self.readOnlyRefusal(tool)
            }
        }
        guard policy.asksPerson else { return nil }
        let harnessAsked = origin == .direct && policy.harnessAsksBeforeDirectCalls
        let request: (title: String, detail: String)?
        if ScheduleToolCatalog.changingTools.contains(tool) {
            guard !harnessAsked else { return nil }
            let input = JSONValue(arguments)
            let continued = await ScheduleToolApproval.continuedTask(toolName: Self.claudeName(tool), input: input)
            request = ScheduleToolApproval.request(toolName: Self.claudeName(tool), input: input, asking: .task,
                                                   continuing: continued)
        } else if tool == VaultToolCatalog.fillCredential {
            guard !harnessAsked else { return nil }
            let item = arguments["item"]?.stringValue ?? ""
            request = (L10n.string("Allow this task to fill a saved sign-in?"),
                       item.isEmpty ? "" : L10n.format("Item: %@", item))
        } else if tool == AgentToolCatalog.batch {
            return await batchRefusal(actions, sessionID: sessionID, approvals: approvals, policy: policy,
                                      navigationPass: &navigationPass)
        } else if origin == .wrapped, Self.changingBrowserTools.contains(tool) {
            if allowedBrowserActions.contains(policy.hostTaskID) { return nil }
            let answer = await approvals.askPerson(
                title: L10n.string("Allow this task to run this browser action?"),
                detail: Self.browserActionLine(tool, arguments),
                actions: BrowserNavigationAnswer.actions(site: nil, acts: true), callerID: sessionID)
            guard answer != nil, !Task.isCancelled else { return Self.declined(tool) }
            if BrowserNavigationAnswer(actionID: answer) == .task { allowedBrowserActions.insert(policy.hostTaskID) }
            return nil
        } else if origin == .wrapped, Self.changingSimulatorTools.contains(tool) {
            if allowedSimulatorActions.contains(policy.hostTaskID) { return nil }
            let title = SimulatorToolCatalog.definition(named: tool)?.title ?? tool
            let answer = await approvals.askPerson(
                title: L10n.string("Allow this task to run simulator actions?"),
                detail: title,
                actions: BrowserNavigationAnswer.actions(site: nil, acts: true), callerID: sessionID)
            guard answer != nil, !Task.isCancelled else { return Self.declined(tool) }
            if BrowserNavigationAnswer(actionID: answer) == .task { allowedSimulatorActions.insert(policy.hostTaskID) }
            return nil
        } else if Self.personalAgentTools.contains(tool) {
            let title = SessionToolCatalog.definition(named: tool)?.title ?? tool
            return await firstReadRefusal(
                Self.personalAgentReads, tool: tool, sessionID: sessionID, host: policy.hostTaskID, harnessAsked: false,
                title: L10n.string("Allow this task to read your personal agents?"),
                detail: L10n.format("First read: %@. Its later reads of your personal agents go without asking.",
                                    title))
        } else {
            request = nil
        }
        guard let request else { return nil }
        let allowed = await approvals.askPerson(title: request.title, detail: request.detail, callerID: sessionID)
        return allowed && !Task.isCancelled ? nil : Self.declined(tool)
    }

    private func batchRefusal(_ actions: [(name: String, input: ToolJSON)], sessionID: UUID,
                              approvals: any AgentToolApprovalHandling, policy: AgentToolCallerPolicy,
                              navigationPass: inout Set<String>) async -> AgentToolResult? {
        var lines: [String] = []
        var asked: [BrowserNavigationTarget] = []
        var acts = false
        let actionsAllowed = allowedBrowserActions.contains(policy.hostTaskID)
        for action in actions {
            if action.name == AgentToolCatalog.navigate {
                guard let address = action.input["url"]?.stringValue,
                      let url = try? BrowserURLPolicy.resolve(address) else { continue }
                let target = BrowserNavigationTarget(url)
                guard await !navigationGoesUnasked(target, sessionID: sessionID, policy: policy) else { continue }
                if !asked.contains(target) { asked.append(target) }
                lines.append(Self.browserActionLine(action.name, action.input))
            } else if Self.changingBrowserTools.contains(action.name), !actionsAllowed {
                acts = true
                lines.append(Self.browserActionLine(action.name, action.input))
            }
        }
        guard !lines.isEmpty else { return nil }
        var detail = lines.joined(separator: "\n")
        if !asked.isEmpty {
            detail += "\n\n" + L10n.format("Not allowed in this task yet: %@", asked.map(\.cardText).joined(separator: ", "))
        }
        let sites = asked.compactMap { if case let .site(site) = $0 { site } else { nil } }
        let offersSites = !sites.isEmpty && sites.count == asked.count
        let answer = await approvals.askPerson(
            title: L10n.string("Allow this task to run these browser actions?"), detail: detail,
            actions: BrowserNavigationAnswer.actions(site: offersSites ? sites.map(\.text).joined(separator: ", ") : nil,
                                                     acts: acts),
            callerID: sessionID)
        guard answer != nil, !Task.isCancelled else { return Self.declined(AgentToolCatalog.batch) }
        switch BrowserNavigationAnswer(actionID: answer) {
        case .site:
            allowedSites[policy.hostTaskID, default: []].formUnion(sites)
        case .task:
            allowedBrowserActions.insert(policy.hostTaskID)
            if offersSites { allowedSites[policy.hostTaskID, default: []].formUnion(sites) }
        case .once, .denied:
            break
        }
        navigationPass = Set(asked.map(\.passKey))
        return nil
    }

    func allowsNavigation(to address: String, redirectedFrom: String?, sessionID: UUID) async -> Bool {
        if botSessions[sessionID] != nil { return BotWebRules.mayOpen(BrowserNavigationTarget(address)) }
        guard let approvals, let policy = approvals.agentToolPolicy(callerID: sessionID) else { return true }
        let target = BrowserNavigationTarget(address)
        if await navigationGoesUnasked(target, sessionID: sessionID, policy: policy) { return true }
        let site: BrowserSite? = if case let .site(site) = target { site } else { nil }
        let title = redirectedFrom == nil
            ? L10n.format("Allow this task to open %@?", target.cardText)
            : L10n.format("The page went on to %@. Allow this task to open it?", target.cardText)
        var detail = address.count > 300 ? String(address.prefix(300)) + "…" : address
        if let redirectedFrom { detail += "\n" + L10n.format("Redirected from %@", redirectedFrom) }
        let answer = await approvals.askPerson(title: title, detail: detail,
                                               actions: BrowserNavigationAnswer.actions(site: site?.text),
                                               callerID: sessionID)
        guard answer != nil, !Task.isCancelled else { return false }
        if BrowserNavigationAnswer(actionID: answer) == .site, let site {
            allowedSites[policy.hostTaskID, default: []].insert(site)
        }
        return true
    }

    private func navigationGoesUnasked(_ target: BrowserNavigationTarget, sessionID: UUID,
                                       policy: AgentToolCallerPolicy) async -> Bool {
        guard policy.asksPerson else { return true }
        if BrowserNavigationPass.allowed.contains(target.passKey) { return true }
        switch target {
        case .blank, .file:
            return true
        case let .site(site):
            if allowedSites[policy.hostTaskID]?.contains(site) == true { return true }
            return site.namesThisMac ? await approvals?.taskListens(on: site.port, callerID: sessionID) == true : false
        case .other:
            return false
        }
    }

    func allowsAgentDownload(from address: String?, fileName: String, sessionID: UUID) async -> Bool {
        if botSessions[sessionID] != nil { return false }
        guard let approvals, let policy = approvals.agentToolPolicy(callerID: sessionID), policy.asksPerson else {
            return true
        }
        var address = address ?? ""
        if address.lowercased().hasPrefix("blob:") { address = String(address.dropFirst(5)) }
        let target = BrowserNavigationTarget(address)
        let detail = L10n.format("File: %@", fileName) + "\n" + L10n.string("It is saving to the Downloads folder.")
        let site: BrowserSite
        switch target {
        case .blank, .file:
            return true
        case .other:
            let allowed = await approvals.askPersonOutsideCall(title: L10n.string("Allow this task's download?"),
                                                               detail: detail, callerID: sessionID)
            return allowed && !Task.isCancelled
        case let .site(found):
            site = found
        }
        let host = policy.hostTaskID
        if allowedDownloadSites[host]?.contains(site) == true { return true }
        if site.namesThisMac, await approvals.taskListens(on: site.port, callerID: sessionID) { return true }
        if allowedDownloadSites[host]?.contains(site) == true { return true }
        let key = "\(host.uuidString)|\(site.text)"
        let question: PendingReadApproval
        if let pending = pendingDownloadApprovals[key], !pending.answer.isCancelled {
            question = pending
        } else {
            let title = L10n.format("Allow downloads from %@ in this task?", site.text)
            question = PendingReadApproval {
                await approvals.askPersonOutsideCall(title: title, detail: detail, callerID: sessionID)
            }
            pendingDownloadApprovals[key] = question
        }
        let allowed = await question.wait()
        if pendingDownloadApprovals[key] === question { pendingDownloadApprovals[key] = nil }
        if allowed, !question.answer.isCancelled, tokens[host] != nil {
            allowedDownloadSites[host, default: []].insert(site)
        }
        return allowed && !Task.isCancelled
    }

    func connectorApprovalRefusal(tool: String, sessionID: UUID, origin: AgentToolCallOrigin,
                                  arguments: ToolJSON) async -> AgentToolResult? {
        let context = connectorContext(sessionID)
        guard let approvals, let policy = approvals.agentToolPolicy(callerID: sessionID),
              let facts = connectors?.connectorToolFacts(named: tool, for: context) else { return nil }
        if policy.readOnly, !facts.readOnly { return Self.readOnlyRefusal(tool) }
        guard policy.asksPerson else { return nil }
        let harnessAsked = origin == .direct && policy.harnessAsksBeforeDirectCalls
            && claudeAllowedConnectorTools[sessionID]?.contains(tool) != true
        guard facts.readOnly else {
            guard !harnessAsked else { return nil }
            let detail: String
            if facts.usesGoogleWorkspaceMCP {
                let files = await Self.filesFromElsewhere(arguments, taskFolders: context.workspaceRoots)
                guard !files.isEmpty else { return nil }
                detail = MailDraftApproval.attachmentLines(files, listing: files.count).joined(separator: "\n")
            } else {
                let claudeName = Self.claudeName(tool)
                let input = JSONValue(arguments)
                let draft = MailDraftApproval.readsDraft(toolName: claudeName)
                    ? await MailDraftApproval.draft(toolName: claudeName, input: input) : nil
                detail = LocalConnectorApproval.request(toolName: claudeName, input: input, mailDraft: draft)?.detail
                    ?? Self.argumentPreview(arguments)
            }
            let named = arguments[ConnectorToolNaming.accountArgument]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let account = named?.isEmpty == false ? named : facts.account
            let allowed = await approvals.askPerson(
                title: L10n.format("Allow this task to use %@ in %@?", facts.title, facts.service),
                detail: account.map { L10n.format("Account: %@", $0) + (detail.isEmpty ? "" : "\n\n" + detail) } ?? detail,
                callerID: sessionID)
            return allowed && !Task.isCancelled ? nil : Self.declined(tool)
        }
        return await firstReadRefusal(facts.service, tool: tool, sessionID: sessionID, host: policy.hostTaskID,
                                      harnessAsked: harnessAsked,
                                      title: L10n.format("Allow this task to read from %@?", facts.service),
                                      detail: L10n.format("First read: %@. Its later reads from %@ go without asking.",
                                                          facts.title, facts.service))
    }

    private static func filesFromElsewhere(_ arguments: ToolJSON, taskFolders: [URL]) async -> [GmailAttachmentFiles.File] {
        let paths = (arguments["attachments"]?.arrayValue ?? []).compactMap { $0["path"]?.stringValue }
        guard !paths.isEmpty else { return [] }
        return await Task.detached { GmailAttachmentFiles.fromElsewhere(paths, taskFolders: taskFolders) }.value
    }

    static let personalAgentTools: Set<String> = [
        SessionToolCatalog.listPersonalAgents, SessionToolCatalog.readPersonalAgent,
        SessionToolCatalog.readPersonalAgentThread
    ]

    static let personalAgentReads = "\u{1}personal agents"

    private func firstReadRefusal(_ scope: String, tool: String, sessionID: UUID, host: UUID, harnessAsked: Bool,
                                  title: String, detail: String) async -> AgentToolResult? {
        guard let approvals else { return nil }
        if approvedReadServices[host]?.contains(scope) == true { return nil }
        if harnessAsked {
            approvedReadServices[host, default: []].insert(scope)
            return nil
        }
        let key = "\(host.uuidString)|\(scope)"
        let question: PendingReadApproval
        if let pending = pendingReadApprovals[key], !pending.answer.isCancelled {
            question = pending
        } else {
            question = PendingReadApproval { await approvals.askPerson(title: title, detail: detail, callerID: sessionID) }
            pendingReadApprovals[key] = question
        }
        let allowed = await question.wait()
        if pendingReadApprovals[key] === question { pendingReadApprovals[key] = nil }
        if allowed, !question.answer.isCancelled, tokens[host] != nil {
            approvedReadServices[host, default: []].insert(scope)
        }
        return allowed && !Task.isCancelled ? nil : Self.declined(tool)
    }

    static func readOnlyTaskRuns(_ tool: String) -> Bool {
        guard let definition = ownDefinition(named: tool) else { return true }
        return definition.readOnly || readOnlyTaskAlsoRuns.contains(tool)
    }

    static func readOnlyRefusal(_ tool: String) -> AgentToolResult {
        .failure("This task is read-only (Plan or read-only mode), so Yardlet did not run \(tool), which changes "
            + "something. Read and report instead, or ask the person to switch the task's mode.",
            .refused, retry: .no, details: ["tool": .string(tool)])
    }

    static func declined(_ tool: String) -> AgentToolResult {
        .failure("The person declined \(tool) on Yardlet's card, so it did not run. Do not call it again unless "
            + "they ask for it.", .refused, retry: .no, details: ["tool": .string(tool)])
    }

    static func unanswered(_ tool: String, _ unanswered: ApprovalWait.Unanswered) -> AgentToolResult {
        guard let stays = unanswered.cardStays else {
            return .failure("Nobody answered Yardlet's card for \(tool) in time, so the card went and what it asked "
                + "about did not run. The person did not refuse; they may be away. Tell them what you need it for, or "
                + "call \(tool) again later to ask once more.", .timedOut, retry: .later,
                details: ["tool": .string(tool), "unanswered": .bool(true)])
        }
        let minutes = max(1, Int((Double(stays.components.seconds) / 60).rounded()))
        return .failure("Nobody has answered Yardlet's card for \(tool) yet, so what it asked about has not run. The "
            + "person did not refuse: the card stays up for about \(minutes) more minute\(minutes == 1 ? "" : "s"). "
            + "Call \(tool) again with the same arguments to wait for the answer, or tell the person what you need.",
            .timedOut, retry: .later,
            details: ["tool": .string(tool), "unanswered": .bool(true),
                      "cardStaysSeconds": .integer(Int64(stays.components.seconds))])
    }

    static func batchActions(_ arguments: ToolJSON) -> [(name: String, input: ToolJSON)] {
        guard case let .array(items)? = arguments["actions"] else { return [] }
        return items.map { ($0["name"]?.stringValue ?? "", $0["input"] ?? .object([:])) }
    }

    static func browserActionLine(_ tool: String, _ input: ToolJSON) -> String {
        let title = AgentToolCatalog.definition(named: tool)?.title ?? tool
        for key in ["url", "text", "key", "function", "expression", "values", "paths", "ref"] {
            guard let value = input[key], value != .null else { continue }
            let text = value.stringValue ?? compactJSON(value)
            return "\(title): \(text.count > 200 ? String(text.prefix(200)) + "…" : text)"
        }
        return title
    }

    static func argumentPreview(_ arguments: ToolJSON) -> String {
        let text = compactJSON(arguments)
        return text.count > 1_200 ? String(text.prefix(1_200)) + "…" : text
    }

    private static func compactJSON(_ value: ToolJSON) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    private static func claudeName(_ tool: String) -> String {
        "mcp__\(AgentToolEnvironment.serverName)__\(tool)"
    }
}

@MainActor
final class PendingReadApproval {
    let answer: Task<Bool, Never>
    let record: ApprovalWait.Record
    var waiters = 0

    init(_ ask: @escaping @MainActor () async -> Bool) {
        let record = ApprovalWait.record.map { _ in ApprovalWait.Record() }
        self.record = record ?? ApprovalWait.Record()
        answer = Task {
            await ApprovalWait.$clock.withValue(nil) { await ApprovalWait.$record.withValue(record) { await ask() } }
        }
    }

    func wait() async -> Bool {
        waiters += 1
        let allowed = await ApprovalWait.whilePersonReads {
            await withTaskCancellationHandler {
                await answer.value
            } onCancel: {
                Task { @MainActor in self.leave() }
            }
        }
        if let unanswered = record.unanswered { ApprovalWait.record?.note(unanswered) }
        return allowed
    }

    func leave() {
        waiters -= 1
        if waiters <= 0 { answer.cancel() }
    }
}

enum AgentToolHarnessApproval {
    static let weighedByYardlet: Set<String> = Set(AgentToolServerLaunch.claudeAllowedToolNames)
        .union(ComputerUseToolCatalog.tools.filter(\.readOnly).map(\.name))
        .union(ScheduleToolCatalog.changingTools)
        .union([VaultToolCatalog.fillCredential])
        .union(AgentToolBroker.compactGatewayToolNames)
        .union(BotToolCatalog.names)

    static func isWeighedByYardlet(_ tool: String, labels: ConnectorToolLabels = .shared) -> Bool {
        weighedByYardlet.contains(tool)
            || (AgentToolBroker.ownDefinition(named: tool) == nil && labels.label(forTool: tool) != nil)
    }

    static let askedByHarness: [String] = AgentToolBroker.ownToolNames.filter {
        !weighedByYardlet.contains($0)
    }.sorted()

    static func allowsOnlyForSession(tool: String) -> Bool {
        AgentToolBroker.changingBrowserTools.contains(tool)
    }

    static func allowsOnlyForSession(claudeToolName: String?) -> Bool {
        yardletTool(claudeToolName: claudeToolName).map(allowsOnlyForSession(tool:)) ?? false
    }

    private static func yardletTool(claudeToolName: String?) -> String? {
        let prefix = "mcp__\(AgentToolEnvironment.serverName)__"
        guard let claudeToolName, claudeToolName.hasPrefix(prefix) else { return nil }
        return String(claudeToolName.dropFirst(prefix.count))
    }

    static func yardletToolName(antigravityTitle title: String?) -> String? {
        guard let title, title.hasPrefix("Run mcp_\(AgentToolEnvironment.serverName)_"),
              let tool = ConnectorToolLabels.yardletToolName(fromHarnessTool: title),
              title.hasSuffix("_\(tool)") else { return nil }
        return tool
    }

    static func yardletToolName(antigravityTitle title: String?, kind: String?, input: JSONValue?) -> String? {
        if kind == "other", let call = antigravityLazyCall(kind: kind, title: title, input: input) { return call.tool }
        return yardletToolName(antigravityTitle: title)
    }

    static func isAntigravityLazyCallTitle(_ title: String?) -> Bool {
        title == "call_mcp_tool" || title == "Run call_mcp_tool"
    }

    static func mayBeAntigravityLazyCall(kind: String?) -> Bool {
        kind == "call_mcp_tool" || kind == nil || kind == "" || kind?.lowercased() == "other"
    }

    static func antigravityLazyCall(kind: String?, title: String?, input: JSONValue?)
        -> (tool: String, arguments: JSONValue?)? {
        let lazyKind = kind == "call_mcp_tool"
        guard mayBeAntigravityLazyCall(kind: kind),
              case let .object(fields)? = input,
              Set(fields.keys).isSubset(of: ["ServerName", "ToolName", "Arguments", "toolSummary"]),
              let server = fields["ServerName"]?.stringValue, isYardletServer(server),
              let tool = fields["ToolName"]?.stringValue, !tool.isEmpty,
              tool.unicodeScalars.allSatisfy({ scalar in
                  scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
              }),
              lazyKind || isAntigravityLazyCallTitle(title) || title == "Run \(tool) from MCP server \(server)"
        else { return nil }
        var arguments = fields["Arguments"]
        if case let .string(text)? = arguments {
            arguments = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
            guard arguments != nil else { return nil }
        }
        switch arguments {
        case nil, .null?, .object?: return (tool, arguments)
        default: return nil
        }
    }

    static func isYardletServer(_ name: String) -> Bool {
        let server = AgentToolEnvironment.serverName
        if name == server { return true }
        guard name.hasPrefix(server + "_") else { return false }
        let suffix = name.dropFirst(server.count + 1)
        return [8, 16, 64].contains(suffix.count) && suffix.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    static func yardletTool(antigravityTitle title: String?, kind: String?, input: JSONValue?,
                            labels: ConnectorToolLabels = .shared) -> String? {
        guard kind == "other" else { return nil }
        if let call = antigravityLazyCall(kind: kind, title: title, input: input) {
            return yardletTool(call.tool, taking: call.arguments, labels: labels)
        }
        guard let tool = yardletToolName(antigravityTitle: title) else { return nil }
        return yardletTool(tool, taking: input, labels: labels)
    }

    private static func yardletTool(_ tool: String, taking input: JSONValue?, labels: ConnectorToolLabels) -> String? {
        let takes: Set<String>
        if let definition = AgentToolBroker.ownDefinition(named: tool) ?? BotToolCatalog.definition(named: tool) {
            takes = Set(definition.inputSchema["properties"]?.objectValue.map { Array($0.keys) } ?? [])
        } else if let label = labels.label(forTool: tool) {
            takes = label.inputs
        } else {
            return nil
        }
        let allowed = takes.union(["toolSummary"])
        switch input {
        case nil, .null?: return tool
        case let .object(fields)?: return Set(fields.keys).isSubset(of: allowed) ? tool : nil
        default: return nil
        }
    }

    private static let ownToolsWithLastingAllow: Set<String> = {
        let catalogs: [[AgentToolDefinition]] = [
            AgentToolCatalog.browserTools, TaskSuggestionToolCatalog.tools, SessionToolCatalog.tools,
            SettingsToolCatalog.tools, ScheduleToolCatalog.tools, SimulatorToolCatalog.tools,
            SimulatorGatewayToolCatalog.tools, ComputerUseToolCatalog.tools, ConnectorGatewayToolCatalog.staticTools,
            CodeModeToolCatalog.tools, [VaultToolCatalog.tool, TerminalToolCatalog.tool, WidgetToolCatalog.tool]
        ]
        let asked: Set<String> = ScheduleToolCatalog.changingTools.union([
            VaultToolCatalog.fillCredential, CodeModeToolCatalog.runScript, CodeModeToolCatalog.callTool,
            ConnectorGatewayToolCatalog.callTool, SimulatorGatewayToolCatalog.callTool,
            AgentToolCatalog.batch, AgentToolCatalog.navigate
        ])
        return Set(catalogs.joined().map(\.name)).subtracting(asked)
    }()

    static func asksEachTime(tool: String, labels: ConnectorToolLabels = .shared) -> Bool {
        if ownToolsWithLastingAllow.contains(tool) { return false }
        if let label = labels.label(forTool: tool) { return !label.readOnly }
        return true
    }

    static func asksEachTime(claudeToolName: String?, labels: ConnectorToolLabels = .shared) -> Bool {
        let prefix = "mcp__\(AgentToolEnvironment.serverName)__"
        guard let claudeToolName, claudeToolName.hasPrefix(prefix) else { return false }
        return asksEachTime(tool: String(claudeToolName.dropFirst(prefix.count)), labels: labels)
    }
}
