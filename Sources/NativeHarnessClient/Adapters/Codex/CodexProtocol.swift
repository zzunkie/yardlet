import Foundation

enum CodexProtocol {
    static func folderPath(_ folder: URL, rules: PathRules = .current, posixPath: @autoclosure () -> String) -> String {
        rules.isWindows ? rules.nativePath(of: folder.standardizedFileURL) : posixPath()
    }

    static func readConfig(
        id: Int64,
        workspaceURL: URL?,
        includeLayers: Bool = true
    ) -> CodexRPCRequest {
        var params: [String: JSONValue] = [
            "includeLayers": .bool(includeLayers)
        ]
        params["cwd"] = workspaceURL.map {
            .string(folderPath($0, posixPath: $0.standardizedFileURL.path(percentEncoded: false)))
        } ?? .null
        return CodexRPCRequest(id: id, method: "config/read", params: .object(params))
    }

    static func listHooks(id: Int64, workspaceURL: URL) -> CodexRPCRequest {
        let folder = folderPath(workspaceURL, posixPath: workspaceURL.standardizedFileURL.path(percentEncoded: false))
        return CodexRPCRequest(id: id, method: "hooks/list", params: .object(["cwds": .array([.string(folder)])]))
    }

    static func accountRateLimits(id: Int64) -> CodexRPCRequest {
        CodexRPCRequest(id: id, method: "account/rateLimits/read", params: .null)
    }

    static func windowsSandboxReadiness(id: Int64) -> CodexRPCRequest {
        CodexRPCRequest(id: id, method: "windowsSandbox/readiness", params: .null)
    }

    static func windowsSandboxSetup(id: Int64, mode: CodexSandboxMode, folder: URL?) -> CodexRPCRequest {
        var params: [String: JSONValue] = ["mode": .string(mode.rawValue)]
        if let path = folder?.nativePath, path.dropFirst().first == ":" { params["cwd"] = .string(path) }
        return CodexRPCRequest(id: id, method: "windowsSandbox/setupStart", params: .object(params))
    }

    static func consumeRateLimitResetCredit(id: Int64, idempotencyKey: String, creditID: String?) -> CodexRPCRequest {
        var params: [String: JSONValue] = ["idempotencyKey": .string(idempotencyKey)]
        if let creditID { params["creditId"] = .string(creditID) }
        return CodexRPCRequest(id: id, method: "account/rateLimitResetCredit/consume", params: .object(params))
    }

    static func accountUsage(id: Int64) -> CodexRPCRequest {
        CodexRPCRequest(id: id, method: "account/usage/read", params: .null)
    }

    static func initialize(id: Int64, clientVersion: String) -> CodexRPCRequest {
        CodexRPCRequest(
            id: id,
            method: "initialize",
            params: .object([
                "clientInfo": .object([
                    "name": .string("native-harness-client"),
                    "title": .string(YardletProduct.name),
                    "version": .string(clientVersion)
                ]),
                "capabilities": .object([
                    "experimentalApi": .bool(true),
                    "requestAttestation": .bool(false)
                ])
            ])
        )
    }

    private static func runtimeWorkspaceRoots(
        cwd: URL,
        additionalRoots: [URL]
    ) -> JSONValue? {
        guard !additionalRoots.isEmpty else { return nil }
        let roots = [cwd] + additionalRoots
        return .array(roots.map { .string(folderPath($0, posixPath: $0.standardizedFileURL.path(percentEncoded: false))) })
    }

    static func startThread(
        id: Int64,
        workspaceURL: URL,
        additionalRoots: [URL] = [],
        config: JSONValue? = nil,
        ephemeral: Bool = false,
        developerInstructions: String? = nil,
        runLocation: CodexRunLocation = .askForApproval
    ) -> CodexRPCRequest {
        var params: [String: JSONValue] = [
            "cwd": .string(folderPath(workspaceURL, posixPath: workspaceURL.standardizedFileURL.path(percentEncoded: false))),
            "ephemeral": .bool(ephemeral)
        ]
        params.merge(runLocation.permissionParams) { _, permission in permission }
        if let roots = runtimeWorkspaceRoots(cwd: workspaceURL, additionalRoots: additionalRoots) {
            params["runtimeWorkspaceRoots"] = roots
        }
        if let config { params["config"] = config }
        if let developerInstructions { params["developerInstructions"] = .string(developerInstructions) }
        return CodexRPCRequest(id: id, method: "thread/start", params: .object(params))
    }

    static func resumeThread(
        id: Int64,
        threadID: String,
        workspaceURL: URL,
        excludeTurns: Bool = false,
        initialTurnsPage: JSONValue? = nil,
        additionalRoots: [URL] = [],
        config: JSONValue? = nil,
        developerInstructions: String? = nil,
        runLocation: CodexRunLocation = .askForApproval
    ) -> CodexRPCRequest {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID),
            "cwd": .string(folderPath(workspaceURL, posixPath: workspaceURL.standardizedFileURL.path(percentEncoded: false)))
        ]
        params.merge(runLocation.permissionParams) { _, permission in permission }
        if let roots = runtimeWorkspaceRoots(cwd: workspaceURL, additionalRoots: additionalRoots) {
            params["runtimeWorkspaceRoots"] = roots
        }
        if let config { params["config"] = config }
        if let developerInstructions { params["developerInstructions"] = .string(developerInstructions) }
        if excludeTurns {
            params["excludeTurns"] = .bool(true)
        }
        if let initialTurnsPage {
            params["initialTurnsPage"] = initialTurnsPage
        }
        return CodexRPCRequest(id: id, method: "thread/resume", params: .object(params))
    }

    static func readThread(
        id: Int64,
        threadID: String,
        includeTurns: Bool = true
    ) -> CodexRPCRequest {
        CodexRPCRequest(
            id: id,
            method: "thread/read",
            params: .object([
                "threadId": .string(threadID),
                "includeTurns": .bool(includeTurns)
            ])
        )
    }

    static func listTurns(
        id: Int64,
        threadID: String,
        cursor: String? = nil,
        limit: Int64? = nil,
        sortDirection: String = "asc",
        itemsView: String = "full"
    ) -> CodexRPCRequest {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID),
            "sortDirection": .string(sortDirection),
            "itemsView": .string(itemsView)
        ]
        if let cursor { params["cursor"] = .string(cursor) }
        if let limit { params["limit"] = .integer(limit) }
        return CodexRPCRequest(id: id, method: "thread/turns/list", params: .object(params))
    }

    static func listItems(
        id: Int64,
        threadID: String,
        turnID: String? = nil,
        cursor: String? = nil,
        limit: Int64? = nil,
        sortDirection: String = "asc"
    ) -> CodexRPCRequest {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID),
            "sortDirection": .string(sortDirection)
        ]
        if let turnID { params["turnId"] = .string(turnID) }
        if let cursor { params["cursor"] = .string(cursor) }
        if let limit { params["limit"] = .integer(limit) }
        return CodexRPCRequest(id: id, method: "thread/items/list", params: .object(params))
    }

    static func startTurn(
        id: Int64,
        threadID: String,
        prompt: String,
        collaborationPreset: CodexCollaborationPreset? = nil,
        runLocation: CodexRunLocation = .askForApproval,
        modelSelection: CodexModelSelection? = nil
    ) -> CodexRPCRequest {
        startTurn(
            id: id,
            threadID: threadID,
            input: [.text(prompt)],
            collaborationPreset: collaborationPreset,
            runLocation: runLocation,
            modelSelection: modelSelection
        )
    }

    static func startTurn(
        id: Int64,
        threadID: String,
        input: [CodexUserInput],
        collaborationPreset: CodexCollaborationPreset? = nil,
        runLocation: CodexRunLocation = .askForApproval,
        modelSelection: CodexModelSelection? = nil,
        turnTrigger: String? = nil,
        runtimeWorkspaceRoots: [URL]? = nil
    ) -> CodexRPCRequest {
        var params: [String: JSONValue] = [
            "threadId": .string(threadID),
            "input": .array(input.map(\.jsonValue))
        ]
        if let turnTrigger { params["turnTrigger"] = .string(turnTrigger) }
        if let runtimeWorkspaceRoots {
            params["runtimeWorkspaceRoots"] = .array(runtimeWorkspaceRoots.map {
                .string(folderPath($0, posixPath: $0.standardizedFileURL.path(percentEncoded: false)))
            })
        }
        if let modelSelection {
            params["model"] = .string(modelSelection.model)
            if let effort = modelSelection.reasoningEffort { params["effort"] = .string(effort) }
            if let tier = modelSelection.serviceTier { params["serviceTier"] = .string(tier) }
        }
        if let collaborationPreset, let model = modelSelection?.model ?? collaborationPreset.model {
            var settings: [String: JSONValue] = ["model": .string(model)]
            if let reasoningEffort = modelSelection?.reasoningEffort ?? collaborationPreset.reasoningEffort {
                settings["reasoning_effort"] = .string(reasoningEffort)
            }
            params["collaborationMode"] = .object([
                "mode": .string(collaborationPreset.mode),
                "settings": .object(settings)
            ])
        }
        params.merge(runLocation.permissionParams) { _, permission in permission }
        return CodexRPCRequest(
            id: id,
            method: "turn/start",
            params: .object(params)
        )
    }

    static func steerTurn(
        id: Int64,
        threadID: String,
        expectedTurnID: String,
        input: [CodexUserInput]
    ) -> CodexRPCRequest {
        CodexRPCRequest(
            id: id,
            method: "turn/steer",
            params: .object([
                "threadId": .string(threadID),
                "expectedTurnId": .string(expectedTurnID),
                "input": .array(input.map(\.jsonValue))
            ])
        )
    }

    static func interruptTurn(id: Int64, threadID: String, turnID: String) -> CodexRPCRequest {
        CodexRPCRequest(
            id: id,
            method: "turn/interrupt",
            params: .object([
                "threadId": .string(threadID),
                "turnId": .string(turnID)
            ])
        )
    }
}

struct CodexEventProjector: Sendable {
    func project(
        _ message: CodexRPCIncomingMessage,
        rawData: Data,
        localSessionID: UUID,
        sequence: UInt64
    ) -> HarnessEventEnvelope? {
        let payload: HarnessEventPayload

        switch message.method {
        case "item/agentMessage/delta":
            guard let delta = message.params?["delta"]?.stringValue else { return nil }
            payload = .assistantDelta(delta)

        case "turn/plan/updated":
            guard let plan = planText(from: message.params) else { return nil }
            payload = .planUpdated(plan)

        case "turn/completed":
            payload = .turnCompleted

        case "error":
            guard message.params?["willRetry"]?.boolValue != true else { return nil }
            let error = CodexTurnErrorPresentation(
                CodexTurnErrorPresentation.notificationError(message.params)
            )
            payload = .error(message: error?.text ?? "Codex reported an error", recoverable: false)

        default:
            return nil
        }

        return HarnessEventEnvelope(
            localSessionID: localSessionID,
            sequence: sequence,
            payload: payload,
            rawProviderEvent: rawData
        )
    }

    private func planText(from params: JSONValue?) -> String? {
        let steps = params?["plan"]?.arrayValue ?? []
        let lines = steps.compactMap { value -> String? in
            guard let step = value["step"]?.stringValue else { return nil }
            let marker = switch value["status"]?.stringValue {
            case "completed": "[x]"
            case "inProgress": "[~]"
            default: "[ ]"
            }
            return "\(marker) \(step)"
        }
        let explanation = params?["explanation"]?.stringValue
        let components = [explanation, lines.isEmpty ? nil : lines.joined(separator: "\n")]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return components.isEmpty ? nil : components.joined(separator: "\n\n")
    }
}

struct CodexActivityProjector: Sendable {
    func project(_ item: JSONValue?) -> HarnessActivity? {
        guard let item,
              let id = item["id"]?.stringValue,
              let kind = item["type"]?.stringValue
        else { return nil }

        let title: String
        let detail: String?
        switch kind {
        case "commandExecution":
            title = "Run command"
            detail = item["command"]?.stringValue
        case "fileChange":
            title = "Change files"
            let paths = item["changes"]?.arrayValue?.compactMap { change in
                change["path"]?.stringValue
            } ?? []
            detail = paths.isEmpty ? nil : paths.joined(separator: ", ")
        case "mcpToolCall":
            let server = item["server"]?.stringValue
            let tool = item["tool"]?.stringValue
            title = [server, tool].compactMap { $0 }.joined(separator: " · ")
            detail = item["pluginId"]?.stringValue
        case "dynamicToolCall":
            title = item["tool"]?.stringValue ?? "Use tool"
            detail = item["namespace"]?.stringValue
        case "collabAgentToolCall":
            title = item["tool"]?.stringValue ?? "Coordinate agent"
            detail = item["prompt"]?.stringValue
        case "subAgentActivity":
            title = item["kind"]?.stringValue ?? "Subagent activity"
            detail = item["agentPath"]?.stringValue
        case "webSearch":
            title = "Search the web"
            detail = item["query"]?.stringValue
        case "imageGeneration":
            title = "Generate image"
            detail = nil
        case "imageView":
            title = "View image"
            detail = nil
        case "contextCompaction":
            title = "Compact context"
            detail = nil
        case "enteredReviewMode":
            title = "Start review"
            detail = item["review"]?["prompt"]?.stringValue
        case "exitedReviewMode":
            title = "Finish review"
            detail = nil
        case "sleep":
            title = "Wait"
            detail = nil
        default:
            return nil
        }

        return HarnessActivity(
            id: id,
            kind: kind,
            title: title.isEmpty ? kind : title,
            detail: detail
        )
    }
}
