import Foundation
import YardletAgentTools

extension AppModel: ExternalAgentHosting {
    func externalAgentCaller(_ client: String, id: UUID) -> SessionToolCaller {
        let harness = AppModelRemoteBridge.newTaskHarness(in: self)
            ?? HarnessCatalog.builtIns.map(\.id).first { runtimeSelections.knownURL(for: $0) != nil } ?? .claudeCode
        return SessionToolCaller(
            id: id, hostTaskID: id, harness: harness,
            workspaceURL: FileManager.default.homeDirectoryForCurrentUser, roots: [], projectID: nil,
            title: L10n.format("%@ (external agent)", client), agentDepth: 0, permission: .standard,
            deadline: .now + .seconds(60), externalClient: client)
    }

    func callExternalAgentTool(named name: String, arguments: ToolJSON, client: String,
                               callerID: UUID) async -> AgentToolResult {
        let caller = externalAgentCaller(client, id: callerID)
        var fields = arguments.objectValue ?? [:]
        switch name {
        case SessionToolCatalog.listProjects:
            return listProjects(caller: caller)
        case SessionToolCatalog.listTasks:
            fields["scope"] = .string("all")
            return await listTasks(JSONValue(.object(fields)), caller: caller)
        case SessionToolCatalog.readTask:
            return await readTask(JSONValue(.object(fields)), caller: caller)
        case SessionToolCatalog.sendMessageToTask:
            return await sendMessageToTask(JSONValue(.object(fields)), caller: caller)
        case SessionToolCatalog.createTask:
            fields["topLevel"] = .bool(true)
            let requested = (fields["project"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
            if requested.isEmpty {
                fields["project"] = nil
                fields["chat"] = .bool(true)
            } else {
                switch externalAgentProject(requested) {
                case let .success(project):
                    fields["project"] = .string(project.primaryRoot.nativePath)
                case let .failure(error):
                    return error.result("Not created")
                }
            }
            return await createChildTask(JSONValue(.object(fields)), caller: caller)
        default:
            return ExternalAgentToolCatalog.unavailable(name)
        }
    }

    func externalAgentProject(_ reference: String) -> Result<Project, SessionToolError> {
        let visible = projects.projects.filter { !$0.isHidden }
        if let id = UUID(uuidString: reference) {
            guard let project = visible.first(where: { $0.id == id }) else {
                return .failure(SessionToolError(message: "that project is no longer in the sidebar.",
                                                 failure: AgentToolFailure(.notFound, retry: .no)))
            }
            return .success(project)
        }
        let path = Self.sessionToolPath(reference)
        let matches = visible.filter { project in
            project.name.caseInsensitiveCompare(reference) == .orderedSame
                || ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot)
                    == ProjectSidebarPresentation.normalizedPath(for: URL(
                        filePath: NSString(string: path).expandingTildeInPath, directoryHint: .isDirectory))
        }
        guard matches.count == 1, let project = matches.first else {
            return .failure(SessionToolError(
                message: matches.isEmpty
                    ? "\(reference) is not a project in Yardlet's sidebar; list_projects gives their names and folders."
                    : "more than one project is named \(reference); give its folder.",
                failure: AgentToolFailure(.invalidArguments, retry: .withChanges)))
        }
        return .success(project)
    }

    static func externalCardText(_ text: String, limit: Int = 600, singleLine: Bool = false) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\u{2028}" || scalar == "\u{2029}" || scalar == "\r" {
                kept.append(singleLine ? " " : "\n")
            } else if scalar == "\t" {
                kept.append(" ")
            } else if !CharacterSet.controlCharacters.contains(scalar), scalar.properties.generalCategory != .format {
                kept.append(scalar)
            }
        }
        var lines: [String] = []
        for line in String(kept).components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(trimmed.isEmpty ? "" : line)
        }
        let cleaned = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)) + "… "
            + L10n.format("(%lld more characters)", Int64(cleaned.count - limit))
    }

    func externalAgentApprovalCard(tool: String, arguments: ToolJSON, client: String,
                                   callerID: UUID) async -> Result<ExternalAgentApprovalCard, ExternalAgentRefusal> {
        let caller = externalAgentCaller(client, id: callerID)
        func refuse(_ message: String) -> Result<ExternalAgentApprovalCard, ExternalAgentRefusal> {
            .failure(ExternalAgentRefusal(result: .failure(message, .invalidArguments, retry: .withChanges)))
        }
        let textKey = tool == SessionToolCatalog.createTask ? "prompt" : "message"
        let text = (arguments[textKey]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return refuse("Not sent: \(textKey) is required.") }
        guard text.count <= SessionToolCatalog.maximumMessageLength else {
            return refuse("Not sent: the \(textKey) is longer than \(SessionToolCatalog.maximumMessageLength) characters.")
        }
        guard !text.hasPrefix("/") else {
            return refuse("Not sent: slash commands are not sent to tasks. Send the request in words instead.")
        }
        let preview = Self.externalCardText(text)
        if tool == SessionToolCatalog.sendMessageToTask {
            let reference = arguments["task_id"]?.stringValue ?? ""
            switch await sessionToolTask(reference, caller: caller) {
            case let .success(target):
                let lines = [L10n.format("Task: %@", Self.externalCardText(target.title, limit: 120, singleLine: true))]
                    + (project(for: target).map { [L10n.format("Project: %@", $0.name)] } ?? [])
                    + (sessionToolPermission(of: target) == .elevated
                        ? [L10n.string("This task runs without asking you.")] : [])
                var pinned = arguments.objectValue ?? [:]
                pinned["task_id"] = .string(target.id.uuidString)
                return .success(ExternalAgentApprovalCard(target: lines.joined(separator: "\n"), preview: preview,
                                                          arguments: .object(pinned)))
            case let .failure(error):
                return .failure(ExternalAgentRefusal(result: error.result("Not sent")))
            }
        }
        let harness: HarnessKind
        switch sessionToolHarness(JSONValue(arguments["harness"] ?? .null), default: caller.harness) {
        case let .success(value): harness = value
        case let .failure(error): return .failure(ExternalAgentRefusal(result: error.result("Not created")))
        }
        if case let .failure(error) = Self.providerOptions(for: harness, model: arguments["model"]?.stringValue,
                                                            effort: arguments["effort"]?.stringValue) {
            return .failure(ExternalAgentRefusal(result: error.result("Not created")))
        }
        var pinned = arguments.objectValue ?? [:]
        pinned["harness"] = .string(harness.rawValue)
        let requested = (arguments["project"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        let place: String
        if requested.isEmpty {
            place = L10n.string("Chat (no project)")
        } else {
            switch externalAgentProject(requested) {
            case let .success(project):
                place = project.name
                pinned["project"] = .string(project.id.uuidString)
            case let .failure(error):
                return .failure(ExternalAgentRefusal(result: error.result("Not created")))
            }
        }
        let choice = ["model", "effort"].compactMap { key in
            arguments[key]?.stringValue.map { Self.externalCardText($0, limit: 60, singleLine: true) }
                .flatMap { $0.isEmpty ? nil : $0 }
        }
        let lines = [L10n.format("Project: %@", place), L10n.format("Harness: %@", harness.displayName)]
            + (choice.isEmpty ? [] : [L10n.format("Model: %@", choice.joined(separator: " · "))])
        return .success(ExternalAgentApprovalCard(target: lines.joined(separator: "\n"), preview: preview,
                                                  arguments: .object(pinned)))
    }

    func externalAgentApprovalsChanged(added: ExternalAgentApproval?, removed: [UUID],
                                       isPending: @escaping @MainActor (UUID) -> Bool) {
        let center = systemNotificationCenter
        if !removed.isEmpty {
            center.removeNotifications(identifiers: removed.map(Self.externalAgentNotificationID))
        }
        guard let added, preferences.object(forKey: TaskNotificationKind.approvalsKey) as? Bool ?? true else { return }
        Task { @MainActor in
            guard (await center.authorization()).isDeliverable,
                  isPending(added.id)
            else { return }
            await center.post(title: added.title, body: [added.target, added.preview].joined(separator: "\n"),
                              identifier: Self.externalAgentNotificationID(added.id))
        }
    }

    nonisolated static func externalAgentNotificationID(_ id: UUID) -> String {
        "yardlet-external-agent-\(id.uuidString)"
    }
}
