import Foundation

struct ACPRawFrame: Sendable {
    let value: JSONValue
    let data: Data
}

struct ACPWireCodec: Sendable {
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()

    init() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.encoder = encoder
    }

    func encodeLine(_ value: JSONValue) throws -> Data {
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    func decodeLine(_ data: Data) throws -> JSONValue {
        let trimmed = data.drop(while: { $0 == 0x0A || $0 == 0x0D })
        return try decoder.decode(JSONValue.self, from: Data(trimmed))
    }
}

enum ACPProtocol {
    static func initialize(id: Int64) -> JSONValue {
        request(
            id: id,
            method: "initialize",
            params: .object([
                "protocolVersion": .integer(1),
                "clientCapabilities": .object([
                    "fs": .object([
                        "readTextFile": .bool(false),
                        "writeTextFile": .bool(false)
                    ]),
                    "terminal": .bool(false)
                ]),
                "clientInfo": .object([
                    "name": .string(YardletProduct.name),
                    "version": .string("0.1.0")
                ])
            ])
        )
    }

    /// `mcpServers` holds only the Yardlet MCP server (ACP stdio form) when the task has one; the
    /// agent's own configured servers stay the agent's. `meta` is the agent's own `_meta` session
    /// options (Grok's `rules` or Antigravity's `systemPrompt` for Yardlet instructions); nil leaves
    /// the field out.
    static func newSession(id: Int64, workspaceURL: URL, mcpServers: [JSONValue] = [],
                           meta: JSONValue? = nil) -> JSONValue {
        var params = sessionParams(workspaceURL: workspaceURL, mcpServers: mcpServers).objectValue ?? [:]
        if let meta { params["_meta"] = meta }
        return request(id: id, method: "session/new", params: .object(params))
    }

    static func loadSession(
        id: Int64,
        providerSessionID: String,
        workspaceURL: URL,
        mcpServers: [JSONValue] = [],
        meta: JSONValue? = nil
    ) -> JSONValue {
        var params = sessionParams(workspaceURL: workspaceURL, mcpServers: mcpServers).objectValue ?? [:]
        params["sessionId"] = .string(providerSessionID)
        if let meta { params["_meta"] = meta }
        return request(id: id, method: "session/load", params: .object(params))
    }

    /// A new session holding a copy of `providerSessionID`'s whole conversation
    /// (`sessionCapabilities.fork`). The agent answers as for `session/new`; it forks from the
    /// session's end, and takes no point inside it.
    static func forkSession(
        id: Int64,
        providerSessionID: String,
        workspaceURL: URL,
        mcpServers: [JSONValue] = [],
        meta: JSONValue? = nil
    ) -> JSONValue {
        var params = sessionParams(workspaceURL: workspaceURL, mcpServers: mcpServers).objectValue ?? [:]
        params["sessionId"] = .string(providerSessionID)
        if let meta { params["_meta"] = meta }
        return request(id: id, method: "session/fork", params: .object(params))
    }

    /// Whether an agent's `initialize` answer offers `session/fork` (Antigravity CLI from 1.5.23).
    static func advertisesSessionFork(agentCapabilities: JSONValue?) -> Bool {
        agentCapabilities?["sessionCapabilities"]?["fork"]?.objectValue != nil
    }

    /// Lets the agent's process drop a session it serves (`sessionCapabilities.close`). The
    /// conversation stays saved, and another process can load it.
    static func closeSession(id: Int64, providerSessionID: String) -> JSONValue {
        request(id: id, method: "session/close", params: .object(["sessionId": .string(providerSessionID)]))
    }

    /// The agent's saved sessions in `workspaceURL`, a page at a time from `cursor`
    /// (`sessionCapabilities.list`). The folder is its real path, as `getcwd` gives it to a CLI
    /// started there and as the CLI saves a session started in a terminal (`/private/tmp/…` for
    /// `/tmp/…`, links resolved), since the agent compares the two character for character.
    static func listSessions(id: Int64, workspaceURL: URL, cursor: String? = nil, rules: PathRules = .current) -> JSONValue {
        var params: [String: JSONValue] = ["cwd": .string(realCwd(workspaceURL, rules: rules))]
        if let cursor { params["cursor"] = .string(cursor) }
        return request(id: id, method: "session/list", params: .object(params))
    }

    static func prompt(id: Int64, providerSessionID: String, text: String) -> JSONValue {
        prompt(id: id, providerSessionID: providerSessionID, text: text, images: [])
    }

    /// ACP prompts are a content-block array. Images are only appended for an agent that
    /// advertised `promptCapabilities.image`; the adapter, not this builder, enforces that.
    /// A prompt without images keeps its single text block, including when the text is empty.
    static func prompt(
        id: Int64,
        providerSessionID: String,
        text: String,
        images: [HarnessUserInput.EncodedImage]
    ) -> JSONValue {
        var blocks: [JSONValue] = []
        if images.isEmpty || !text.isEmpty {
            blocks.append(.object([
                "type": .string("text"),
                "text": .string(text)
            ]))
        }
        for image in images {
            blocks.append(.object([
                "type": .string("image"),
                "mimeType": .string(image.mimeType),
                "data": .string(image.base64Data)
            ]))
        }
        return request(
            id: id,
            method: "session/prompt",
            params: .object([
                "sessionId": .string(providerSessionID),
                "prompt": .array(blocks)
            ])
        )
    }

    static func cancel(providerSessionID: String) -> JSONValue {
        notification(
            method: "session/cancel",
            params: .object(["sessionId": .string(providerSessionID)])
        )
    }

    static func permissionResponse(id: JSONValue, optionID: String?) -> JSONValue {
        let outcome: JSONValue
        if let optionID {
            outcome = .object([
                "outcome": .string("selected"),
                "optionId": .string(optionID)
            ])
        } else {
            outcome = .object(["outcome": .string("cancelled")])
        }
        return response(id: id, result: .object(["outcome": outcome]))
    }

    static func methodNotFound(id: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .integer(-32601),
                "message": .string("Method not supported by Yardlet")
            ])
        ])
    }

    /// A folder as ACP's `cwd`: its absolute path as the platform writes it, without a trailing
    /// separator, as a shell's `pwd` gives it (`C:\Users\me\proj` on Windows, not a file URL's
    /// `/C:/Users/me/proj/`). An agent can compare it with the folder it saved a session in
    /// character for character (OpenCode's `session/list` lists nothing for `/project/` when its
    /// sessions are in `/project`).
    static func cwd(_ folder: URL, rules: PathRules = .current) -> String {
        rules.nativePath(of: folder.standardizedFileURL)
    }

    /// `cwd` with the folder's links resolved where it exists, as `getcwd` gives it to a CLI started
    /// there (`/private/tmp/x` for `/tmp/x`; on a Mac each name in the case the volume keeps).
    static func realCwd(_ folder: URL, rules: PathRules = .current) -> String {
        let path = cwd(folder, rules: rules)
        // `CanonicalPath` gives a Windows path as a file URL's path writes it (`/C:/…`).
        return CanonicalPath.resolve(path).map { rules.nativePath($0) } ?? path
    }

    private static func sessionParams(workspaceURL: URL, mcpServers: [JSONValue]) -> JSONValue {
        .object([
            "cwd": .string(cwd(workspaceURL)),
            "mcpServers": .array(mcpServers)
        ])
    }

    /// ACP requires every agent to take stdio MCP servers; `mcpCapabilities` advertises only the
    /// optional HTTP and SSE transports. An agent that nonetheless answers `stdio: false`, or
    /// `mcpCapabilities: false`, is taken at its word.
    static func acceptsStdioMCPServers(initializeResult result: JSONValue) -> Bool {
        let capabilities = result["agentCapabilities"]?["mcpCapabilities"]
        if capabilities == .bool(false) { return false }
        return capabilities?["stdio"] != .bool(false)
    }

    /// Whether an agent gives the MCP servers a session brings in `mcpServers` to every session in the
    /// same folder on its process rather than to that session alone. OpenCode (2.4.1) adds them to the
    /// folder's MCP service under their names: the next session there with a server of the same name
    /// replaces the earlier one's, and every session in the folder lists the tools of each, until the
    /// process ends. `ACPAdapter` therefore never opens two tasks' sessions in one folder on one process.
    static func sharesMCPServersInFolder(_ harness: HarnessKind) -> Bool {
        harness == .openCode
    }

    /// A folder as `ACPAdapter` tells such an agent's folders apart: one key for every spelling of it.
    /// OpenCode registers a loaded session's servers under the folder it saved the session in, which
    /// may be another spelling of the `cwd` it accepts for it (`/tmp/x` for `/private/tmp/x`). The key
    /// is `realCwd`, compared on Windows in the case NTFS compares (`PathRules.key`).
    static func folderKey(_ folder: URL, rules: PathRules = .current) -> String {
        rules.key(realCwd(folder, rules: rules))
    }

    /// Whether an agent's `initialize` answer is the one it gives while signed out. Kiro CLI starts its
    /// engine only with a sign-in: until then it answers `initialize` for itself, with no session
    /// loading or listing, and every other request with "Authentication required". A process started
    /// after the sign-in advertises both.
    static func answersWithoutSignIn(_ harness: HarnessKind, agentCapabilities: JSONValue?) -> Bool {
        harness == .kiroCLI && agentCapabilities?["loadSession"]?.boolValue != true
    }

    static func request(id: Int64, method: String, params: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": .integer(id),
            "method": .string(method),
            "params": params
        ])
    }

    private static func notification(method: String, params: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "method": .string(method),
            "params": params
        ])
    }

    private static func response(id: JSONValue, result: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ])
    }
}

struct ACPToolCallState: Sendable {
    enum Status: String, Sendable {
        case pending, inProgress = "in_progress", completed, failed
    }

    var activity: HarnessActivity
    let status: Status

    func payload(isStart: Bool) -> HarnessEventPayload {
        switch status {
        case .completed, .failed: .activityCompleted(activity)
        case .pending, .inProgress:
            isStart ? .activityStarted(activity) : .activityUpdated(activity)
        }
    }
}

struct ACPEventProjector: Sendable {
    func payloads(from update: JSONValue) -> [HarnessEventPayload] {
        switch update["sessionUpdate"]?.stringValue {
        case "agent_message_chunk":
            guard update["content"]?["type"]?.stringValue == "text",
                  let text = update["content"]?["text"]?.stringValue else { return [] }
            return [.assistantDelta(text)]

        case "agent_thought_chunk":
            guard let text = update["content"]?["text"]?.stringValue
                ?? update["content"]?.contentText else { return [] }
            return [.reasoningDelta(text)]

        case "tool_call", "tool_call_update":
            guard let state = toolCall(from: update) else { return [] }
            return [state.payload(isStart: update["sessionUpdate"]?.stringValue == "tool_call")]

        case "plan":
            let lines = update["entries"]?.arrayValue?.compactMap { entry -> String? in
                guard let content = entry["content"]?.stringValue else { return nil }
                let status = entry["status"]?.stringValue ?? "pending"
                return "[\(status)] \(content)"
            } ?? []
            return lines.isEmpty ? [] : [.planUpdated(lines.joined(separator: "\n"))]

        default:
            return []
        }
    }

    func toolCall(from update: JSONValue, previous: ACPToolCallState? = nil) -> ACPToolCallState? {
        guard var activity = activity(from: update, fallback: previous?.activity) else { return nil }
        // ACP updates are patches: an omitted status changes content, not lifecycle.
        // In particular, late background output must not reopen a completed tool.
        let status = update["status"]?.stringValue.flatMap(ACPToolCallState.Status.init(rawValue:))
            ?? previous?.status ?? .pending
        activity.outcome = status == .failed ? .failed : nil
        return ACPToolCallState(activity: activity, status: status)
    }

    func activity(from update: JSONValue, fallback: HarnessActivity? = nil) -> HarnessActivity? {
        guard let id = update["toolCallId"]?.stringValue ?? fallback?.id else { return nil }
        let title = update["title"]?.stringValue ?? fallback?.title ?? L10n.string("Tool call")
        let kind = update["kind"]?.stringValue ?? fallback?.kind ?? "other"
        let content = contentProjection(update["content"])
        // The files a call changes travel together: an update that names any replaces them all.
        let diffs = content.diffs.isEmpty ? fallback?.diffs ?? [] : content.diffs
        return HarnessActivity(
            id: id,
            kind: kind,
            title: title,
            detail: detail(from: update) ?? fallback?.detail,
            input: inputText(from: update) ?? fallback?.input,
            output: content.output ?? outputText(from: update["rawOutput"]) ?? fallback?.output,
            diff: diffs.first,
            additionalDiffs: diffs.count > 1 ? Array(diffs.dropFirst()) : nil
        )
    }

    /// The change a `session/request_permission` tool call would make, from its diff content: the
    /// replacements in one file, or a new file's contents. A request that changes several files
    /// keeps the request's own summary, since the card previews one file.
    func permissionPreview(from toolCall: JSONValue) -> PermissionRequestPreview? {
        let diffs = contentProjection(toolCall["content"]).diffs
        guard diffs.count == 1, let diff = diffs.first else { return nil }
        let replacements = diff.replacements
        if replacements.count == 1, diff.oldText == nil, let content = diff.newText {
            return .write(path: diff.path, content: PermissionPreviewText(bounding: content))
        }
        let edits = replacements.prefix(PermissionRequestPreview.editLimit).map { edit in
            PermissionEditPreview(
                oldText: PermissionPreviewText(bounding: edit.oldText ?? ""),
                newText: PermissionPreviewText(bounding: edit.newText ?? ""),
                replacesAll: false
            )
        }
        return .edits(
            path: diff.path,
            edits: Array(edits),
            omittedEditCount: max(0, replacements.count - PermissionRequestPreview.editLimit)
        )
    }

    private func outputText(from rawOutput: JSONValue?) -> String? {
        guard let rawOutput, rawOutput != .null else { return nil }
        if case let .string(text) = rawOutput {
            return text.isEmpty ? nil : text
        }
        if let items = rawOutput["content"]?.arrayValue {
            let texts = items.compactMap { $0["text"]?.stringValue ?? $0["content"]?["text"]?.stringValue }
            let joined = texts.joined(separator: "\n")
            if !joined.isEmpty { return joined }
        }
        if let text = rawOutput["text"]?.stringValue ?? rawOutput["output"]?.stringValue, !text.isEmpty {
            return text
        }
        return rawOutput.readableText
    }

    /// ACP tool content is a list that mixes text, terminal output, and file changes. Yardlet
    /// keeps every file change, one diff for each file in the order the files first appear, and
    /// joins the readable blocks as the tool output. A provider that changes one file in several
    /// places (Antigravity's `edit_file` with several hunks) sends a diff for each place; they
    /// become that file's edits, in the order sent.
    private func contentProjection(
        _ content: JSONValue?
    ) -> (output: String?, diffs: [HarnessActivityDiff]) {
        guard let items = content?.arrayValue else { return (nil, []) }
        var chunks: [String] = []
        var paths: [String] = []
        var editsByPath: [String: [HarnessActivityDiff.Edit]] = [:]
        for item in items {
            switch item["type"]?.stringValue {
            case "diff":
                guard let path = item["path"]?.stringValue else { continue }
                let edit = HarnessActivityDiff.Edit(
                    oldText: item["oldText"]?.stringValue,
                    newText: item["newText"]?.stringValue
                )
                if editsByPath[path] == nil { paths.append(path) }
                editsByPath[path, default: []].append(edit)
            default:
                // A terminal block only carries an identifier until the client hosts the
                // terminal, so it contributes nothing unless the provider inlined output.
                if let text = item["content"]?["text"]?.stringValue
                    ?? item["text"]?.stringValue
                    ?? item["output"]?.stringValue {
                    chunks.append(text)
                }
            }
        }
        let diffs = paths.compactMap { path -> HarnessActivityDiff? in
            guard let edits = editsByPath[path], let first = edits.first else { return nil }
            return HarnessActivityDiff(
                path: path,
                oldText: first.oldText,
                newText: first.newText,
                edits: edits.count > 1 ? edits : nil
            )
        }
        let output = chunks.joined(separator: "\n")
        return (output.isEmpty ? nil : output, diffs)
    }

    private func inputText(from update: JSONValue) -> String? {
        var sections: [String] = []
        if let rawInput = update["rawInput"] {
            let command = rawInput["command"]?.stringValue
            if case let .object(object) = rawInput, object.count > 1 || command == nil {
                if let command { sections.append(command) }
                if let rendered = rawInput.readableText { sections.append(rendered) }
            } else if let command {
                sections.append(command)
            } else if let rendered = rawInput.readableText {
                sections.append(rendered)
            }
        }
        let locations = update["locations"]?.arrayValue?.compactMap { location -> String? in
            guard let path = location["path"]?.stringValue else { return nil }
            guard let line = location["line"]?.doubleValue else { return path }
            return "\(path):\(Int(line))"
        } ?? []
        if !locations.isEmpty { sections.append(locations.joined(separator: "\n")) }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    /// Grok publishes prompt usage on its `_x.ai/session/update` turn-completed extension.
    /// The same projector also accepts standard-looking `usage` / `_meta.usage` objects so
    /// future ACP providers can expose the canonical value without another UI-specific path.
    func usage(from value: JSONValue) -> HarnessProtocolUsage? {
        let usage = value["usage"] ?? value["_meta"]?["usage"] ?? value
        let inputTokens = unsigned(usage["inputTokens"] ?? usage["input_tokens"])
        let cachedInputTokens = unsigned(
            usage["cachedReadTokens"]
                ?? usage["cacheReadInputTokens"]
                ?? usage["cache_read_input_tokens"]
                ?? usage["cachedInputTokens"]
        )
        let outputTokens = unsigned(usage["outputTokens"] ?? usage["output_tokens"])
        let reasoningTokens = unsigned(usage["reasoningTokens"] ?? usage["reasoning_tokens"])
        let contextWindowTokens = unsigned(
            usage["contextWindowTokens"]
                ?? usage["context_window_tokens"]
                ?? usage["contextWindowSize"]
                ?? usage["context_window_size"]
        )
        let contextUsedTokens = unsigned(
            usage["contextUsedTokens"]
                ?? usage["context_used_tokens"]
                ?? usage["contextTokens"]
                ?? usage["context_tokens"]
        )
        let directCost = (usage["costUSD"] ?? usage["costUsd"] ?? usage["total_cost_usd"])?
            .doubleValue
        let costTicks = (usage["costUsdTicks"] ?? usage["total_cost_usd_ticks"])?
            .doubleValue
        let totalCostUSD = directCost ?? costTicks.map { $0 / 10_000_000_000 }

        guard inputTokens != nil || cachedInputTokens != nil || outputTokens != nil
                || reasoningTokens != nil || totalCostUSD != nil
                || contextWindowTokens != nil || contextUsedTokens != nil else {
            return nil
        }
        return HarnessProtocolUsage(
            inputTokens: inputTokens,
            cachedInputTokens: cachedInputTokens,
            outputTokens: outputTokens,
            reasoningTokens: reasoningTokens,
            totalCostUSD: totalCostUSD,
            contextWindowTokens: contextWindowTokens,
            contextUsedTokens: contextUsedTokens,
            extensionValues: [:]
        )
    }

    /// ACP's `usage_update` session update: `used` tokens in the context window of `size`, and the
    /// session's `cost` so far (`amount`, `currency`). OpenCode, Kimi Code and Hermes send it after
    /// a turn.
    func contextUsage(fromUsageUpdate update: JSONValue) -> HarnessProtocolUsage? {
        guard update["sessionUpdate"]?.stringValue == "usage_update",
              let used = unsigned(update["used"]), let size = unsigned(update["size"]), size > 0 else { return nil }
        let cost = update["cost"]
        let costUSD = cost?["currency"]?.stringValue?.uppercased() == "USD" ? cost?["amount"]?.doubleValue : nil
        return HarnessProtocolUsage(
            inputTokens: nil,
            cachedInputTokens: nil,
            outputTokens: nil,
            reasoningTokens: nil,
            totalCostUSD: costUSD,
            contextWindowTokens: size,
            contextUsedTokens: used,
            extensionValues: [:]
        )
    }

    /// Whether a title names an `update_steps` tool call: `"update_steps"` or `"Run update_steps"`
    /// as Antigravity titles the call.
    static func isUpdateStepsByTitle(_ title: String) -> Bool {
        title == "update_steps" || title == "Run update_steps"
    }

    /// Whether an ACP tool call event carries `update_steps` with a steps array in its `rawInput`.
    static func isUpdateSteps(_ update: JSONValue) -> Bool {
        guard isUpdateStepsByTitle(update["title"]?.stringValue ?? "") else { return false }
        let kind = update["kind"]?.stringValue ?? ""
        guard kind.isEmpty || kind.lowercased() == "other" else { return false }
        return update["rawInput"]?["steps"]?.arrayValue != nil
    }

    /// Whether an ACP tool call state represents an `update_steps` call, checking both title and
    /// kind (empty or `"other"`), so unrelated calls such as `"Read update_steps"` are not matched.
    static func isUpdateStepsActivity(_ activity: HarnessActivity) -> Bool {
        guard isUpdateStepsByTitle(activity.title) else { return false }
        return activity.kind.isEmpty || activity.kind.lowercased() == "other"
    }

    /// Converts the `rawInput` of an `update_steps` tool call to plan text that
    /// `ConversationPlan.parse` reads as `[status] title` lines. Empty or whitespace-only titles
    /// are skipped, and all Unicode line breaks (including `\r\n`, NEL, LS, PS) are flattened.
    static func planFromUpdateSteps(_ rawInput: JSONValue) -> String? {
        guard let steps = rawInput["steps"]?.arrayValue else { return nil }
        let lines = steps.compactMap { step -> String? in
            guard let title = step["title"]?.stringValue else { return nil }
            let clean = title.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !clean.isEmpty else { return nil }
            let status = step["status"]?.stringValue ?? "pending"
            let normalized = status == "done" ? "completed" : status
            return "[\(normalized)] \(clean)"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func detail(from update: JSONValue) -> String? {
        if let command = update["rawInput"]?["command"]?.stringValue {
            return command
        }
        if let text = update["content"]?.arrayValue?.compactMap({ item in
            item["content"]?["text"]?.stringValue ?? item["text"]?.stringValue
        }).joined(separator: "\n"), !text.isEmpty {
            return text
        }
        return nil
    }

    private func unsigned(_ value: JSONValue?) -> UInt64? {
        guard let number = value?.doubleValue,
              number.isFinite,
              number >= 0,
              number <= Double(UInt64.max) else { return nil }
        return UInt64(number)
    }
}

extension JSONValue {
    var integerValue: Int64? {
        guard case let .integer(value) = self else { return nil }
        return value
    }
}
