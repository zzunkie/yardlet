import Foundation

struct ClaudeRawFrame: Equatable, Sendable {
    let value: JSONValue
    let data: Data
}

struct ClaudeSessionNotFound: LocalizedError, Equatable, Sendable {
    let providerSessionID: String
    let providerMessage: String

    static var notice: String {
        L10n.string(
            "Claude Code could not find this saved conversation, so it cannot continue here. Start a new task to continue."
        )
    }

    var errorDescription: String? {
        providerMessage.isEmpty ? Self.notice : "\(Self.notice)\n\n\(providerMessage)"
    }

    static func explains(_ message: String) -> Bool {
        message.contains("No conversation found with session ID")
    }

    static func explains(_ error: any Error) -> Bool {
        if error is Self { return true }
        let message = error.localizedDescription
        return explains(message) || message.contains(Self.notice)
    }
}

struct ClaudeLaunchConfiguration: Equatable, Sendable {
    let providerSessionID: String
    let workspaceURL: URL
    let resumesExistingSession: Bool
    var additionalRoots: [URL] = []
    var chromeIntegration = false
    var contextLimit: UInt64? = nil
    var sessionName: String? = nil
    var agentToolConfigPath: String? = nil
    var additionalClaudeAllowedToolNames: [String] = []
    var forkSource: HarnessSessionForkSource? = nil
    var permissionMode: String? = nil
    var model: String? = nil
    var clean = false
    var keepsNoHistory = false
    var appendSystemPrompt: String? = nil
    var appendSystemPromptPath: String? = nil
    var settings: String? = nil
    var botPolicy: HarnessBotSessionPolicy? = nil
}

enum ClaudePermissionMode {
    static let manual = "manual"
    static let plan = "plan"
    static let bypassPermissions = "bypassPermissions"
    static let selectable: [String] = [manual, plan, "acceptEdits", "auto", "dontAsk", bypassPermissions]

    static func launchArgument(for mode: String?) -> String {
        guard let mode, selectable.contains(mode), mode != manual else { return "default" }
        return mode
    }

    static func displayName(_ mode: String) -> String? {
        switch mode {
        case manual: L10n.string("Manual")
        case "plan": L10n.string("Plan")
        case "acceptEdits": L10n.string("Accept edits")
        case "auto": L10n.string("Auto")
        case "dontAsk": L10n.string("Don't ask")
        case bypassPermissions: L10n.string("Bypass permissions")
        default: nil
        }
    }

    static func isElevated(_ mode: String?) -> Bool {
        mode == bypassPermissions
    }

    static let acceptEdits = "acceptEdits"
    static let auto = "auto"

    static func freedom(_ mode: String?) -> Int {
        switch mode {
        case plan: 0
        case acceptEdits: 2
        case auto: 3
        case bypassPermissions: 4
        default: 1
        }
    }
}

enum ClaudeAnswerableTool {
    static let askUserQuestion = "AskUserQuestion"
    static let exitPlanMode = "ExitPlanMode"
    static let names: Set<String> = [askUserQuestion, exitPlanMode]
}

enum ClaudeProgressUpdate {
    static func isProgressUpdate(_ block: JSONValue) -> Bool {
        guard block["type"]?.stringValue == "thinking", let signature = block["signature"]?.stringValue,
              let data = Data(base64Encoded: signature.padding(
                  toLength: (signature.count + 3) / 4 * 4, withPad: "=", startingAt: 0)) else { return false }
        let bytes = [UInt8](data)
        guard let outer = field(2, in: bytes[...]), let inner = field(1, in: outer),
              let kind = field(8, in: inner) else { return false }
        return String(decoding: kind, as: UTF8.self) == "narration"
    }

    private static func field(_ number: UInt64, in bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        var index = bytes.startIndex
        func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < bytes.endIndex, shift < 64 {
                let byte = bytes[index]
                index += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while index < bytes.endIndex {
            guard let key = varint() else { return nil }
            switch key & 7 {
            case 0:
                guard varint() != nil else { return nil }
            case 1, 5:
                let size = key & 7 == 1 ? 8 : 4
                guard bytes.endIndex - index >= size else { return nil }
                index += size
            case 2:
                guard let length = varint(), length <= UInt64(bytes.endIndex - index) else { return nil }
                let value = bytes[index..<(index + Int(length))]
                index += Int(length)
                if key >> 3 == number { return value }
            default:
                return nil
            }
        }
        return nil
    }
}

struct ClaudePermissionSuggestionOffer: Equatable, Sendable {
    let action: PermissionRequestAction
    let updates: [JSONValue]
}

enum ClaudePermissionSuggestions {
    enum ActionID {
        static let allow = "allow"
        static let deny = "deny"
        static let allowForSession = "allow_session"
        static let allowAlways = "allow_always"
    }

    private static let sessionDestinations: Set<String> = ["session", "cliArg"]
    private static let settingsDestinations = ["localSettings", "projectSettings", "userSettings"]
    private static let modeNames: [String: String] = [
        "default": "Manual",
        "plan": "Plan",
        "acceptEdits": "Accept edits",
        "auto": "Auto",
        "dontAsk": "Don't ask"
    ]

    static func actions(for offer: ClaudePermissionSuggestionOffer) -> [PermissionRequestAction] {
        [
            PermissionRequestAction(
                id: ActionID.allow,
                text: LocalizedText("Allow"),
                decision: .allow,
                kind: "allow_once"
            ),
            offer.action,
            PermissionRequestAction(
                id: ActionID.deny,
                text: LocalizedText("Deny"),
                decision: .deny,
                kind: "reject_once"
            )
        ]
    }

    static func sessionOffer(from request: JSONValue) -> ClaudePermissionSuggestionOffer? {
        guard case var .object(fields) = request, let updates = request["permission_suggestions"]?.arrayValue else {
            return offer(from: request)
        }
        fields["permission_suggestions"] = .array(updates.map { update in
            guard case var .object(rule) = update, let destination = rule["destination"]?.stringValue,
                  settingsDestinations.contains(destination) else { return update }
            rule["destination"] = .string("session")
            return .object(rule)
        })
        return offer(from: .object(fields))
    }

    static func offer(from request: JSONValue) -> ClaudePermissionSuggestionOffer? {
        guard request["suppress_always_allow_rule"]?.boolValue != true,
              request["classifier_approvable"]?.boolValue != false,
              let updates = request["permission_suggestions"]?.arrayValue,
              !updates.isEmpty else { return nil }

        var destinations: Set<String> = []
        var sessionMode: String?
        for update in updates {
            guard let destination = update["destination"]?.stringValue,
                  sessionDestinations.contains(destination)
                    || settingsDestinations.contains(destination) else { return nil }
            switch update["type"]?.stringValue {
            case "addRules":
                guard update["behavior"]?.stringValue == "allow" else { return nil }
            case "addDirectories":
                break
            case "setMode":
                guard sessionDestinations.contains(destination),
                      let mode = update["mode"]?.stringValue,
                      modeNames[mode] != nil,
                      sessionMode == nil || sessionMode == mode else { return nil }
                sessionMode = mode
            default:
                return nil
            }
            destinations.insert(destination)
        }

        let settings = settingsDestinations.filter(destinations.contains)
        let action: PermissionRequestAction
        if settings.isEmpty {
            action = PermissionRequestAction(
                id: ActionID.allowForSession,
                text: sessionMode.flatMap { modeNames[$0] }.map {
                    LocalizedText("Allow and switch to %@ mode for this session", LocalizedText($0))
                } ?? LocalizedText("Allow for session"),
                decision: .allow,
                kind: ActionID.allowForSession
            )
        } else {
            guard sessionMode == nil else { return nil }
            let places = settings.map(placeName)
            let joined = places.count == 1 ? places[0] : LocalizedText.verbatim(places.map(\.resolved).joined(separator: ", "))
            action = PermissionRequestAction(
                id: ActionID.allowAlways,
                text: LocalizedText(settings.contains("userSettings") ? "Always allow in every project (saved to %@)"
                                        : "Always allow in this project (saved to %@)", joined),
                decision: .allow,
                kind: ActionID.allowAlways
            )
        }
        return ClaudePermissionSuggestionOffer(action: action, updates: updates)
    }

    private static func placeName(_ destination: String) -> LocalizedText {
        switch destination {
        case "projectSettings": LocalizedText("shared .claude/settings.json")
        case "userSettings": LocalizedText("Claude Code user settings")
        default: .verbatim(".claude/settings.local.json")
        }
    }
}

enum ClaudeProtocol {
    static func flagSettings(id: String, settings: JSONValue) -> JSONValue {
        controlRequest(id: id, request: .object(["subtype": .string("apply_flag_settings"), "settings": settings]))
    }

    static func settings(id: String) -> JSONValue {
        controlRequest(id: id, request: .object(["subtype": .string("get_settings")]))
    }

    static func contextUsage(id: String) -> JSONValue {
        controlRequest(id: id, request: .object([
            "subtype": .string("get_context_usage"), "detail": .string("summary")
        ]))
    }

    static func contextUsage(from response: JSONValue) -> HarnessProtocolUsage? {
        guard let used = ClaudeEventProjector.unsigned(response["totalTokens"]),
              let window = ClaudeEventProjector.unsigned(response["rawMaxTokens"])
                ?? ClaudeEventProjector.unsigned(response["maxTokens"]),
              window > 0 else { return nil }
        let categories: [HarnessContextBreakdown.Category] = (response["categories"]?.arrayValue ?? []).compactMap { row in
            guard let name = row["name"]?.stringValue,
                  let tokens = ClaudeEventProjector.unsigned(row["tokens"]) else { return nil }
            let kind = row["kind"]?.stringValue.flatMap(HarnessContextBreakdown.Category.Kind.init(rawValue:))
                ?? (row["isDeferred"]?.boolValue == true ? .deferred : HarnessContextBreakdown.kind(forName: name))
            return HarnessContextBreakdown.Category(name: name, tokens: tokens, kind: kind)
        }
        return HarnessProtocolUsage(
            inputTokens: nil,
            cachedInputTokens: nil,
            outputTokens: nil,
            reasoningTokens: nil,
            totalCostUSD: nil,
            contextWindowTokens: window,
            contextUsedTokens: used,
            extensionValues: [:],
            contextBreakdown: HarnessContextBreakdown(
                categories: categories,
                windowTokens: window,
                autoCompactThresholdTokens: ClaudeEventProjector.unsigned(response["autoCompactThreshold"]),
                isAutoCompactEnabled: response["isAutoCompactEnabled"]?.boolValue ?? false,
                autoCompactSource: response["autocompactSource"]?.stringValue
            ),
            contextWindowModel: response["model"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    static func rewindFiles(id: String, userMessageID: String, dryRun: Bool) -> JSONValue {
        .object(["type": .string("control_request"), "request_id": .string(id), "request": .object([
            "subtype": .string("rewind_files"), "user_message_id": .string(userMessageID), "dry_run": .bool(dryRun)
        ])])
    }
    static func initialize(id: String, promptSuggestions: Bool = false) -> JSONValue {
        var request: [String: JSONValue] = [
            "subtype": .string("initialize"),
            "hooks": .null
        ]
        if promptSuggestions { request["promptSuggestions"] = .bool(true) }
        return controlRequest(id: id, request: .object(request))
    }

    static func setPromptSuggestionsPaused(id: String, paused: Bool) -> JSONValue {
        controlRequest(id: id, request: .object([
            "subtype": .string("set_prompt_suggestions_paused"), "paused": .bool(paused)
        ]))
    }

    static func promptSuggestion(in value: JSONValue) -> String? {
        guard value["type"]?.stringValue == "prompt_suggestion",
              value["parent_tool_use_id"]?.stringValue?.isEmpty != false else { return nil }
        return NextMessageSuggestionText.normalized(value["suggestion"]?.stringValue)
    }

    static func userMessage(
        _ prompt: String,
        sessionID: String,
        uuid: String? = nil,
        priority: HarnessFollowUpPriority? = nil
    ) -> JSONValue {
        followUp(.object([
            "type": .string("user"),
            "message": .object([
                "role": .string("user"),
                "content": .string(prompt)
            ]),
            "parent_tool_use_id": .null,
            "session_id": .string(sessionID)
        ]), text: prompt, uuid: uuid, priority: priority)
    }

    static func restartContinuation(sessionID: String, after cut: TurnCut = .quit) -> JSONValue {
        .object([
            "type": .string("user"),
            "message": .object([
                "role": .string("user"),
                "content": .string(RestartContinuation.claudeText(after: cut))
            ]),
            "parent_tool_use_id": .null,
            "session_id": .string(sessionID),
            "origin": .object(["kind": .string(RestartContinuation.claudeOrigin)])
        ])
    }

    static func userMessage(
        text: String,
        images: [HarnessUserInput.EncodedImage],
        sessionID: String,
        uuid: String? = nil,
        priority: HarnessFollowUpPriority? = nil
    ) -> JSONValue {
        guard !images.isEmpty else {
            return userMessage(text, sessionID: sessionID, uuid: uuid, priority: priority)
        }
        var blocks: [JSONValue] = []
        if !text.isEmpty {
            blocks.append(.object(["type": .string("text"), "text": .string(text)]))
        }
        for image in images {
            blocks.append(.object([
                "type": .string("image"),
                "source": .object([
                    "type": .string("base64"),
                    "media_type": .string(image.mimeType),
                    "data": .string(image.base64Data)
                ])
            ]))
        }
        return followUp(.object([
            "type": .string("user"),
            "message": .object([
                "role": .string("user"),
                "content": .array(blocks)
            ]),
            "parent_tool_use_id": .null,
            "session_id": .string(sessionID)
        ]), text: text, uuid: uuid, priority: priority)
    }

    private static func followUp(
        _ message: JSONValue,
        text: String,
        uuid: String?,
        priority: HarnessFollowUpPriority?
    ) -> JSONValue {
        guard var object = message.objectValue, uuid != nil || priority != nil else { return message }
        if let uuid { object["uuid"] = .string(uuid) }
        if let priority { object["priority"] = .string(priority.rawValue) }
        if TaskMessage.parse(text) != nil {
            object["isSynthetic"] = .bool(true)
        } else {
            object["origin"] = .object(["kind": .string("human")])
        }
        return .object(object)
    }

    static func cancelAsyncMessage(id: String, messageUUID: String) -> JSONValue {
        controlRequest(id: id, request: .object([
            "subtype": .string("cancel_async_message"), "message_uuid": .string(messageUUID)
        ]))
    }

    static let sendNowCapability = "interrupt_send_now_v1"

    static func sendNow(id: String, messageUUID: String) -> JSONValue {
        controlRequest(id: id, request: .object([
            "subtype": .string("interrupt"), "send_now": .bool(true), "message_uuid": .string(messageUUID)
        ]))
    }

    static func initCapabilities(in value: JSONValue) -> Set<String>? {
        guard value["type"]?.stringValue == "system", value["subtype"]?.stringValue == "init",
              value["parent_tool_use_id"]?.stringValue?.isEmpty != false,
              let members = value["capabilities"]?.arrayValue else { return nil }
        return Set(members.compactMap(\.stringValue))
    }

    static func commandLifecycle(in value: JSONValue) -> (messageID: String, state: String)? {
        guard value["type"]?.stringValue == "command_lifecycle",
              let messageID = value["command_uuid"]?.stringValue, !messageID.isEmpty,
              let state = value["state"]?.stringValue else { return nil }
        return (messageID, state)
    }

    static func startsMainResponse(_ value: JSONValue) -> Bool {
        guard value["parent_tool_use_id"]?.stringValue?.isEmpty != false else { return false }
        switch value["type"]?.stringValue {
        case "stream_event": return value["event"]?["type"]?.stringValue == "message_start"
        case "assistant": return true
        default: return false
        }
    }

    static func stopTask(id: String, taskID: String) -> JSONValue {
        controlRequest(id: id, request: .object([
            "subtype": .string("stop_task"), "task_id": .string(taskID)
        ]))
    }

    static func backgroundTasks(id: String, toolUseID: String) -> JSONValue {
        controlRequest(id: id, request: .object([
            "subtype": .string("background_tasks"), "tool_use_id": .string(toolUseID)
        ]))
    }

    static func interrupt(id: String) -> JSONValue {
        controlRequest(
            id: id,
            request: .object(["subtype": .string("interrupt")])
        )
    }

    static let abortedTerminalReasons: Set<String> = ["aborted_streaming", "aborted_tools"]

    static func endsAbortedTurn(_ value: JSONValue, allowingUnstatedReason: Bool) -> Bool {
        guard value["type"]?.stringValue == "result",
              value["parent_tool_use_id"]?.stringValue?.isEmpty != false,
              value["is_error"]?.boolValue == true,
              value["subtype"]?.stringValue == "error_during_execution" else { return false }
        guard let reason = value["terminal_reason"]?.stringValue else { return allowingUnstatedReason }
        return abortedTerminalReasons.contains(reason)
    }

    static func endedByStop(_ payload: HarnessEventPayload) -> HarnessEventPayload {
        guard case var .activityCompleted(activity) = payload, activity.outcome != nil else { return payload }
        activity.outcome = .stopped
        activity.output = nil
        activity.images = nil
        return .activityCompleted(activity)
    }

    static func turnCut(ofResult value: JSONValue) -> TurnCut? {
        guard value["type"]?.stringValue == "result",
              value["parent_tool_use_id"]?.stringValue?.isEmpty != false,
              value["is_error"]?.boolValue == true,
              value["terminal_reason"].map({ $0.stringValue == "api_error" }) ?? true,
              value["api_error_status"] == nil || value["api_error_status"] == .null,
              let text = value["result"]?.stringValue else { return nil }
        if value["api_error"]?.stringValue == "computer_slept" || text.contains("while your computer was asleep") {
            return .sleep
        }
        if text.contains("Unable to connect to API:") || text.localizedCaseInsensitiveContains("certificate") { return nil }
        return connectionWordings.contains { text.contains($0) } ? .connection : nil
    }

    static func endsTurnOnTransientError(_ value: JSONValue) -> Bool {
        guard value["type"]?.stringValue == "result",
              value["parent_tool_use_id"]?.stringValue?.isEmpty != false,
              value["is_error"]?.boolValue == true,
              value["subtype"]?.stringValue != "error_max_turns" else { return false }
        let words = value["result"]?.stringValue ?? ""
        if let status = value["api_error_status"]?.doubleValue
            ?? words.firstMatch(of: /API Error:? \(?(\d{3})\b/).flatMap({ Double($0.1) }) {
            return status == 429 || status >= 500
        }
        guard let reason = value["terminal_reason"]?.stringValue else { return turnCut(ofResult: value) != nil }
        return reason == "api_error"
    }

    static let connectionWordings = [
        "Can't reach the API server", "No internet route", "Connection dropped", "Connection refused",
        "Unable to connect to API", "Connection to the API was lost", "Connection lost",
        "Connection closed before the response finished", "Request timed out", "socket connection was closed",
        "ECONNRESET", "ECONNREFUSED", "ETIMEDOUT", "ENOTFOUND", "EAI_AGAIN", "ENETUNREACH", "EHOSTUNREACH",
    ]

    static func renameSession(id: String, title: String, sessionID: String) -> JSONValue {
        controlRequest(
            id: id,
            request: .object([
                "subtype": .string("rename_session"),
                "title": .string(title),
                "source": .string("host"),
                "session_id": .string(sessionID)
            ])
        )
    }

    static func setModel(id: String, model: String) -> JSONValue {
        controlRequest(
            id: id,
            request: .object(["subtype": .string("set_model"), "model": .string(model)])
        )
    }

    static func setPermissionMode(id: String, mode: String) -> JSONValue {
        controlRequest(
            id: id,
            request: .object([
                "subtype": .string("set_permission_mode"),
                "mode": .string(mode)
            ])
        )
    }

    static func announcedPermissionMode(in value: JSONValue) -> String? {
        guard value["type"]?.stringValue == "system",
              value["subtype"]?.stringValue == "status",
              let mode = value["permissionMode"]?.stringValue,
              !mode.isEmpty else { return nil }
        return selectorPermissionMode(mode)
    }

    static func initialPermissionMode(in response: JSONValue) -> String? {
        guard let mode = response["current_permission_mode"]?.stringValue
                ?? response["permissionMode"]?.stringValue,
              !mode.isEmpty else { return nil }
        return selectorPermissionMode(mode)
    }

    static func initialModel(in response: JSONValue) -> String? {
        guard let model = response["current_model"]?.stringValue
                ?? response["model"]?.stringValue,
              !model.isEmpty else { return nil }
        return model
    }

    private static func selectorPermissionMode(_ mode: String) -> String {
        mode == "default" ? "manual" : mode
    }

    static func bypassRefusal(of request: JSONValue) -> String? {
        guard request["classifier_approvable"]?.boolValue == false, request["matched_ask_rule"]?.objectValue == nil,
              ["safetyCheck", "subcommandResults"].contains(request["decision_reason_type"]?.stringValue)
        else { return nil }
        let flagged = request["decision_reason"]?.stringValue ?? "a removal it could not rule out"
        return "Claude Code's own safety check stopped this command, not the user, and Bypass permissions shows no "
            + "prompt for it. The command was NOT run, so don't claim it did. What was flagged: \(flagged) If the command "
            + "deletes nothing, send it again in plain syntax that bash and zsh both read. If it deletes anything, by rm "
            + "or any other means, don't send that part again and don't get around the check another way: finish the "
            + "rest, then tell the user what you wanted to delete and why, and leave the removal to them."
    }

    static func permissionResponse(
        requestID: String,
        decision: PermissionDecision,
        originalInput: JSONValue,
        answers: [PermissionQuestionAnswer] = [],
        denialMessage: String? = nil,
        updatedPermissions: [JSONValue]? = nil
    ) -> JSONValue {
        let response: JSONValue
        switch decision {
        case .allow:
            var allow: [String: JSONValue] = [
                "behavior": .string("allow"),
                "updatedInput": answers.isEmpty
                    ? originalInput
                    : answeredInput(originalInput, answers: answers)
            ]
            if let updatedPermissions {
                allow["updatedPermissions"] = .array(updatedPermissions)
            }
            response = .object(allow)
        case .deny:
            let reason = denialMessage?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            response = .object([
                "behavior": .string("deny"),
                "message": .string(reason.isEmpty ? "User denied this action" : reason),
                "interrupt": .bool(false)
            ])
        }

        return .object([
            "type": .string("control_response"),
            "response": .object([
                "subtype": .string("success"),
                "request_id": .string(requestID),
                "response": response
            ])
        ])
    }

    static func elicitationForm(_ request: JSONValue) -> PermissionRequestStructure? {
        guard request["subtype"]?.stringValue == "elicitation",
              [nil, .null, .string("form")].contains(request["mode"]),
              let schema = request["requested_schema"],
              case .success = CodexMCPElicitationForm.parse(schema) else { return nil }
        return .mcpForm(schema: schema, order: request["property_order"]?.arrayValue?.compactMap(\.stringValue))
    }

    static func elicitationResponse(
        requestID: String,
        action: CodexMCPElicitationAction,
        content: JSONValue? = nil
    ) -> JSONValue {
        var response: [String: JSONValue] = ["action": .string(action.rawValue)]
        if action == .accept { response["content"] = content ?? .object([:]) }
        return .object([
            "type": .string("control_response"),
            "response": .object([
                "subtype": .string("success"),
                "request_id": .string(requestID),
                "response": .object(response)
            ])
        ])
    }

    private static func answeredInput(
        _ originalInput: JSONValue,
        answers: [PermissionQuestionAnswer]
    ) -> JSONValue {
        var object = originalInput.objectValue ?? [:]
        let multiSelectQuestions = Set(
            (originalInput["questions"]?.arrayValue ?? []).compactMap { entry -> String? in
                guard entry["multiSelect"]?.boolValue == true else { return nil }
                return entry["question"]?.stringValue
            }
        )
        var map: [String: JSONValue] = [:]
        for answer in answers {
            let values = answer.values
            guard let first = values.first else { continue }
            map[answer.question] = multiSelectQuestions.contains(answer.question)
                ? .array(values.map(JSONValue.string))
                : .string(first)
        }
        object["answers"] = .object(map)
        return .object(object)
    }

    static func structure(toolName: String?, input: JSONValue) -> PermissionRequestStructure? {
        switch toolName {
        case ClaudeAnswerableTool.askUserQuestion:
            let questions = questions(from: input)
            return questions.isEmpty ? nil : .questions(questions)
        case ClaudeAnswerableTool.exitPlanMode:
            guard let plan = input["plan"]?.stringValue,
                  !plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return .plan(plan)
        default:
            return nil
        }
    }

    static func preview(toolName: String?, input: JSONValue) -> PermissionRequestPreview? {
        switch toolName {
        case "Edit":
            guard let path = filePath(input), let edit = editPreview(input) else { return nil }
            return .edits(path: path, edits: [edit], omittedEditCount: 0)
        case "MultiEdit":
            guard let path = filePath(input) else { return nil }
            let entries = input["edits"]?.arrayValue ?? []
            let edits = entries.prefix(PermissionRequestPreview.editLimit).compactMap(editPreview)
            guard !edits.isEmpty else { return nil }
            return .edits(
                path: path,
                edits: edits,
                omittedEditCount: max(0, entries.count - PermissionRequestPreview.editLimit)
            )
        case "Write":
            guard let path = filePath(input),
                  let content = input["content"]?.stringValue else { return nil }
            return .write(path: path, content: PermissionPreviewText(bounding: content))
        case "Bash", "PowerShell":
            guard let command = input["command"]?.stringValue, !command.isEmpty else { return nil }
            let description = input["description"]?.stringValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            return .command(
                PermissionPreviewText(bounding: command),
                description: description?.isEmpty == false ? description : nil
            )
        default:
            return nil
        }
    }

    static func filePath(_ input: JSONValue) -> String? {
        input["file_path"]?.stringValue.map(WorkspaceFileLocation.namedByAgent)
    }

    private static func editPreview(_ input: JSONValue) -> PermissionEditPreview? {
        guard let old = input["old_string"]?.stringValue,
              let new = input["new_string"]?.stringValue else { return nil }
        return PermissionEditPreview(
            oldText: PermissionPreviewText(bounding: old),
            newText: PermissionPreviewText(bounding: new),
            replacesAll: input["replace_all"]?.boolValue == true
        )
    }

    private static func questions(from input: JSONValue) -> [PermissionQuestion] {
        (input["questions"]?.arrayValue ?? []).compactMap { entry in
            guard let question = entry["question"]?.stringValue, !question.isEmpty else {
                return nil
            }
            let options = (entry["options"]?.arrayValue ?? []).compactMap { option in
                option["label"]?.stringValue.flatMap { label in
                    label.isEmpty ? nil : PermissionQuestionOption(
                        label: label,
                        description: option["description"]?.stringValue,
                        preview: option["preview"]?.stringValue.flatMap {
                            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
                        }
                    )
                }
            }
            guard !options.isEmpty else { return nil }
            return PermissionQuestion(
                question: question,
                header: entry["header"]?.stringValue,
                options: options,
                allowsMultipleSelections: entry["multiSelect"]?.boolValue == true,
                allowsCustomAnswer: true
            )
        }
    }

    static func answeredQuestions(input: JSONValue, result: JSONValue?) -> HarnessAnsweredQuestions? {
        guard let recorded = result?["answers"]?.objectValue else { return nil }
        let questions = questions(from: input)
        guard !questions.isEmpty else { return nil }
        let unanswered: Set<String> = ["", "(notes only)", "[No preference]"]
        let answers = questions.compactMap { question -> PermissionQuestionAnswer? in
            let values: [String]
            switch recorded[question.question] {
            case let .string(text)?:
                values = question.allowsMultipleSelections ? (splitJoinedAnswers(text) ?? [text]) : [text]
            case let .array(items)?:
                values = items.compactMap(\.stringValue)
            default:
                return nil
            }
            let labels = Set(question.options.map(\.label))
            let picked = question.options.map(\.label).filter(values.contains)
            let own = values.filter { !labels.contains($0) && !unanswered.contains($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard !picked.isEmpty || !own.isEmpty else { return nil }
            return PermissionQuestionAnswer(
                question: question.question, selectedLabels: picked,
                customAnswer: own.isEmpty ? nil : own.joined(separator: ", ")
            )
        }
        return HarnessAnsweredQuestions(questions: questions, answers: answers)
    }

    static func splitJoinedAnswers(_ text: String) -> [String]? {
        var values: [String] = []
        var rest = Substring(text)
        while true {
            if rest.hasPrefix("\"") {
                var end: String.Index?
                var escaped = false
                var index = rest.index(after: rest.startIndex)
                while index < rest.endIndex {
                    let character = rest[index]
                    if escaped {
                        escaped = false
                    } else if character == "\\" {
                        escaped = true
                    } else if character == "\"" {
                        end = index
                        break
                    }
                    index = rest.index(after: index)
                }
                guard let end,
                      let data = String(rest[...end]).data(using: .utf8),
                      let value = try? JSONDecoder().decode(String.self, from: data) else { return nil }
                values.append(value)
                rest = rest[rest.index(after: end)...]
            } else {
                let separator = rest.range(of: ", ")
                let value = separator.map { rest[..<$0.lowerBound] } ?? rest
                if value.contains("\"") { return nil }
                values.append(String(value))
                rest = separator.map { rest[$0.lowerBound...] } ?? ""
            }
            if rest.isEmpty { break }
            guard rest.hasPrefix(", ") else { return nil }
            rest = rest.dropFirst(2)
            if rest.isEmpty { return nil }
        }
        return values
    }

    private static func controlRequest(id: String, request: JSONValue) -> JSONValue {
        .object([
            "type": .string("control_request"),
            "request_id": .string(id),
            "request": request
        ])
    }
}

struct ClaudeWireCodec: Sendable {
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.encoder = encoder
        self.decoder = JSONDecoder()
    }

    func encodeLine(_ value: JSONValue) throws -> Data {
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    func decodeLine(_ data: Data) throws -> JSONValue {
        let trimmed = data.drop(while: { $0 == 0x0A || $0 == 0x0D })
        let value = try decoder.decode(JSONValue.self, from: Data(trimmed))
        guard value.objectValue != nil else {
            throw HarnessAdapterError.invalidProviderEvent("Claude frame must be an object")
        }
        return value
    }
}

struct ClaudeEventProjector: Sendable {
    static let commandOutputPrefix = "claude-command:"

    func payloads(
        from value: JSONValue,
        activities: [String: HarnessActivity] = [:]
    ) -> [HarnessEventPayload] {
        guard value["parent_tool_use_id"]?.stringValue?.isEmpty != false else { return [] }
        switch value["type"]?.stringValue {
        case "system":
            guard value["subtype"]?.stringValue == "local_command_output",
                  let content = value["content"]?.stringValue,
                  let id = value["uuid"]?.stringValue else { return [] }
            return [.activityCompleted(HarnessActivity(
                id: Self.commandOutputPrefix + id, kind: "command", title: L10n.string("Command output"), output: content
            ))]
        case "stream_event":
            guard value["event"]?["type"]?.stringValue == "content_block_delta" else { return [] }
            let delta = value["event"]?["delta"]
            if delta?["type"]?.stringValue == "thinking_delta",
               let thinking = delta?["thinking"]?.stringValue ?? delta?["text"]?.stringValue {
                return [.reasoningDelta(thinking)]
            }
            guard delta?["type"]?.stringValue == "text_delta",
                  let text = delta?["text"]?.stringValue else {
                return []
            }
            return [.assistantDelta(text)]

        case "assistant":
            let blocks = value["message"]?["content"]?.arrayValue ?? []
            let text = blocks.compactMap { block -> String? in
                guard block["type"]?.stringValue == "text" else { return nil }
                return block["text"]?.stringValue
            }.joined()
            func thinking(isProgressUpdate: Bool) -> String {
                blocks.compactMap { block -> String? in
                    guard block["type"]?.stringValue == "thinking",
                          ClaudeProgressUpdate.isProgressUpdate(block) == isProgressUpdate else { return nil }
                    return block["thinking"]?.stringValue ?? block["text"]?.stringValue
                }.joined()
            }
            var payloads: [HarnessEventPayload] = []
            let reasoning = thinking(isProgressUpdate: false)
            if !reasoning.isEmpty {
                payloads.append(.reasoningCompleted(reasoning))
            }
            let progress = thinking(isProgressUpdate: true)
            if !progress.isEmpty {
                payloads.append(.progressUpdateCompleted(progress))
            }
            if !text.isEmpty {
                payloads.append(.assistantMessageCompleted(text))
            }
            payloads.append(contentsOf: blocks.compactMap { block in
                guard block["type"]?.stringValue == "tool_use" else { return nil }
                return .activityStarted(toolUseActivity(block))
            })
            return payloads

        case "user":
            return (value["message"]?["content"]?.arrayValue ?? []).compactMap { block in
                guard block["type"]?.stringValue == "tool_result",
                      let toolUseID = block["tool_use_id"]?.stringValue else { return nil }
                return .activityCompleted(
                    toolResultActivity(block, toolUseID: toolUseID, started: activities[toolUseID])
                )
            }

        case "result":
            var payloads: [HarnessEventPayload] = []
            if let usage = usage(from: value) {
                payloads.append(.usageUpdated(usage))
            }
            if value["is_error"]?.boolValue == true {
                payloads.append(
                    .error(
                        message: value["result"]?.stringValue ?? "Claude reported an error",
                        recoverable: true,
                        transient: ClaudeProtocol.endsTurnOnTransientError(value) ? true : nil
                    )
                )
            }
            payloads.append(.turnCompleted)
            return payloads

        default:
            return []
        }
    }

    func usage(from value: JSONValue) -> HarnessProtocolUsage? {
        let usage = value["usage"]
        let inputTokens = unsigned(usage?["input_tokens"] ?? usage?["inputTokens"])
        let cachedInputTokens = unsigned(
            usage?["cache_read_input_tokens"] ?? usage?["cacheReadInputTokens"]
        )
        let outputTokens = unsigned(usage?["output_tokens"] ?? usage?["outputTokens"])
        let totalCostUSD = (value["total_cost_usd"] ?? value["totalCostUSD"])?.doubleValue
        let contextWindowTokens = value["modelUsage"]?.objectValue?.values
            .compactMap { unsigned($0["contextWindow"] ?? $0["context_window"]) }
            .max()
        guard inputTokens != nil || cachedInputTokens != nil || outputTokens != nil
                || totalCostUSD != nil else { return nil }
        return HarnessProtocolUsage(
            inputTokens: inputTokens,
            cachedInputTokens: cachedInputTokens,
            outputTokens: outputTokens,
            reasoningTokens: nil,
            totalCostUSD: totalCostUSD,
            contextWindowTokens: contextWindowTokens,
            contextUsedTokens: nil,
            extensionValues: [:]
        )
    }

    private func unsigned(_ value: JSONValue?) -> UInt64? {
        Self.unsigned(value)
    }

    static func unsigned(_ value: JSONValue?) -> UInt64? {
        value?.unsignedCount.map { min($0, 1 << 50) }
    }

    static func rateLimit(from info: JSONValue?) -> HarnessRateLimit? {
        let status: HarnessRateLimit.Status
        switch info?["status"]?.stringValue {
        case "allowed": status = .allowed
        case "allowed_warning": status = .warning
        case "rejected": status = .rejected
        default: return nil
        }
        let window = rateLimitWindow(info?["rateLimitType"]?.stringValue)
        let measured = info?["unifiedWindows"]?.objectValue ?? [:]
        return HarnessRateLimit(
            status: status,
            window: window?.window,
            model: window?.model,
            resetsAt: epochDate(info?["resetsAt"]),
            usedFraction: fraction(info?["utilization"]),
            isUsingOverage: info?["isUsingOverage"]?.boolValue == true,
            windows: measured.keys.sorted().compactMap { key in
                guard let window = rateLimitWindow(key),
                      let used = fraction(measured[key]?["utilization"]) else { return nil }
                return HarnessRateLimit.WindowUsage(
                    window: window.window,
                    model: window.model,
                    usedFraction: used,
                    resetsAt: epochDate(measured[key]?["resetsAt"])
                )
            }
        )
    }

    static func rateLimit(inMessage message: String, writtenAt: Date) -> HarnessRateLimit? {
        guard let reset = message.firstMatch(
            of: /resets (?:([A-Z][a-z]{2}) (\d{1,2})(?:, (\d{4}))?(?: at|,) )?(\d{1,2})(?::(\d{2}))?([ap]m)(?: \(([^)]+)\))?/
        ), let hour = Int(reset.4), (1...12).contains(hour) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = reset.7.flatMap { TimeZone(identifier: String($0)) } ?? .current
        var time = DateComponents(hour: hour % 12 + (reset.6 == "pm" ? 12 : 0), minute: reset.5.flatMap { Int($0) } ?? 0)
        let resetsAt: Date?
        if let month = reset.1 {
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            guard let index = months.firstIndex(of: String(month)) else { return nil }
            time.year = reset.3.flatMap { Int($0) } ?? calendar.component(.year, from: writtenAt)
            time.month = index + 1
            time.day = reset.2.flatMap { Int($0) }
            resetsAt = calendar.date(from: time)
        } else {
            resetsAt = calendar.nextDate(after: writtenAt, matching: time, matchingPolicy: .nextTime)
        }
        guard let resetsAt else { return nil }
        let window = message.firstMatch(of: /^You've hit your (session|weekly|Opus|Sonnet|Fable|usage credit) limit/)
            .flatMap { match -> (window: HarnessRateLimit.Window, model: String?)? in
                switch match.1 {
                case "session": (.session, nil)
                case "weekly": (.weekly, nil)
                case "usage credit": (.overage, nil)
                default: (.model, String(match.1))
                }
            }
        return HarnessRateLimit(status: .rejected, window: window?.window, model: window?.model, resetsAt: resetsAt,
            message: message)
    }

    private static func rateLimitWindow(
        _ type: String?
    ) -> (window: HarnessRateLimit.Window, model: String?)? {
        switch type {
        case "five_hour": return (.session, nil)
        case "seven_day": return (.weekly, nil)
        case "seven_day_opus": return (.model, "Opus")
        case "seven_day_sonnet": return (.model, "Sonnet")
        case "seven_day_overage_included": return (.model, "Fable")
        case "overage": return (.overage, nil)
        default: return nil
        }
    }

    private static func epochDate(_ value: JSONValue?) -> Date? {
        guard let seconds = value?.doubleValue, seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func fraction(_ value: JSONValue?) -> Double? {
        guard let number = value?.doubleValue, number.isFinite, number >= 0 else { return nil }
        return number
    }

    static func retry(from frame: JSONValue) -> HarnessProviderRetry? {
        guard let attempt = frame["attempt"]?.doubleValue, let budget = frame["max_retries"]?.doubleValue,
              attempt >= 1, budget >= 1, attempt <= 10_000, budget <= 10_000 else { return nil }
        let status = frame["error_status"]?.doubleValue
        let cause: HarnessProviderRetry.Cause = switch frame["error"]?.stringValue {
        case "overloaded": .overloaded
        case "rate_limit": .rateLimited
        case "server_error": .serverError
        default:
            switch status {
            case 529?: .overloaded
            case 429?: .rateLimited
            case let code? where code >= 500: .serverError
            case nil where frame["error_status"] == .null: .connection
            default: .other
            }
        }
        return HarnessProviderRetry(attempt: Int(attempt), maxRetries: Int(budget), cause: cause)
    }

    static func compactionBoundary(from frame: JSONValue) -> HarnessContextCompaction {
        HarnessContextCompaction(
            phase: .completed,
            tokensBefore: unsigned(frame["compact_metadata"]?["pre_tokens"]),
            tokensAfter: unsigned(frame["compact_metadata"]?["post_tokens"]),
            providerID: frame["uuid"]?.stringValue
        )
    }

    private func toolUseActivity(_ block: JSONValue) -> HarnessActivity {
        let name = block["name"]?.stringValue ?? L10n.string("Claude activity")
        let input = block["input"]
        return HarnessActivity(
            id: block["id"]?.stringValue ?? UUID().uuidString,
            kind: name,
            title: name,
            detail: input?["command"]?.stringValue,
            input: toolInputText(input, tool: name),
            diff: Self.fileChange(toolName: name, input: input)
        )
    }

    static func fileChange(toolName: String, input: JSONValue?) -> HarnessActivityDiff? {
        guard let input, let path = ClaudeProtocol.filePath(input), !path.isEmpty else { return nil }
        switch toolName {
        case "Edit":
            guard let old = input["old_string"]?.stringValue, let new = input["new_string"]?.stringValue else {
                return nil
            }
            return HarnessActivityDiff(path: path, oldText: old, newText: new)
        case "Write":
            guard let content = input["content"]?.stringValue else { return nil }
            return HarnessActivityDiff(path: path, newText: content)
        default:
            return nil
        }
    }

    static let toolInputFields: [String: [String]] = [
        "Bash": ["command", "description", "timeout", "run_in_background"],
        "PowerShell": ["command", "description", "timeout", "run_in_background"],
        "Read": ["file_path", "offset", "limit", "pages"],
        "Write": ["file_path", "content"],
        "Edit": ["file_path", "old_string", "new_string", "replace_all"],
        "MultiEdit": ["file_path", "edits"],
        "NotebookEdit": ["notebook_path", "cell_id", "edit_mode", "cell_type", "new_source"],
        "Glob": ["pattern", "path"],
        "Grep": ["pattern", "path", "glob", "type", "output_mode"],
        "WebFetch": ["url", "prompt"],
        "WebSearch": ["query", "allowed_domains", "blocked_domains"],
        "Agent": ["prompt", "subagent_type", "description", "model"],
        "Task": ["prompt", "subagent_type", "description", "model"],
        "REPL": ["code", "description", "timeout"]
    ]

    private func toolInputText(_ input: JSONValue?, tool: String) -> String? {
        guard let input else { return nil }
        guard let fields = Self.toolInputFields[tool], let object = input.objectValue,
              let lead = object[fields[0]]?.stringValue, !lead.isEmpty else {
            return input.readableText
        }
        let names = fields.dropFirst().filter { object[$0] != nil }
            + object.keys.filter { !fields.contains($0) }.sorted()
        var blocks = [lead]
        var lines: [String] = []
        for name in names {
            guard let text = fieldText(object[name]) else { continue }
            if text.contains("\n") {
                if !lines.isEmpty { blocks.append(lines.joined(separator: "\n")) }
                lines = []
                blocks.append("\(name):\n\(text)")
            } else {
                lines.append("\(name): \(text)")
            }
        }
        if !lines.isEmpty { blocks.append(lines.joined(separator: "\n")) }
        return blocks.joined(separator: "\n\n")
    }

    private func fieldText(_ value: JSONValue?) -> String? {
        switch value {
        case nil, .null?, .bool(false)?:
            return nil
        case let .array(items)? where !items.isEmpty && items.allSatisfy({ $0.stringValue != nil }):
            return items.compactMap(\.stringValue).joined(separator: ", ")
        case let value?:
            return value.readableText
        }
    }

    private func toolResultActivity(
        _ block: JSONValue,
        toolUseID: String,
        started: HarnessActivity?
    ) -> HarnessActivity {
        HarnessActivity(
            id: toolUseID,
            kind: started?.kind ?? "tool_result",
            title: started?.title ?? L10n.string("Tool result"),
            detail: started?.detail,
            outcome: block["is_error"]?.boolValue == true ? .failed : nil,
            input: started?.input,
            output: block["content"]?.contentText,
            images: block["content"]?.contentImages
        )
    }
}

extension JSONValue {
    var objectValue: [String: JSONValue]? {
        guard case let .object(value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case let .array(value) = self else { return nil }
        return value
    }

    var boolValue: Bool? {
        guard case let .bool(value) = self else { return nil }
        return value
    }
}
