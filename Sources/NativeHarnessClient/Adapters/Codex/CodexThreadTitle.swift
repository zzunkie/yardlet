import Foundation

enum CodexThreadTitle {
    static let preferredModel = "gpt-5.6-luna"
    static let requestCharacterLimit = 2_000
    static let timeout: Duration = .seconds(30)

    static func startThread(id: Int64, workspaceURL: URL, model: String?) -> CodexRPCRequest {
        var params: [String: JSONValue] = [
            "cwd": .string(CodexProtocol.folderPath(workspaceURL,
                                                    posixPath: workspaceURL.standardizedFileURL.path(percentEncoded: false))),
            "approvalPolicy": .string("never"),
            "sandbox": .string("read-only"),
            "ephemeral": .bool(true),
            "config": .object([
                "model_reasoning_effort": .string("low"),
                "web_search": .string("disabled"),
                "features.apps": .bool(false),
                "features.hooks": .bool(false),
                "features.multi_agent": .bool(false),
                "features.plugins": .bool(false),
                "features.shell_snapshot": .bool(false)
            ])
        ]
        if let model { params["model"] = .string(model) }
        return CodexRPCRequest(id: id, method: "thread/start", params: .object(params))
    }

    static func startRecentConversationThread(id: Int64, folder: URL, model: String?,
                                              mcpServers: [String]) -> CodexRPCRequest {
        let thread = startThread(id: id, workspaceURL: folder, model: model)
        guard case var .object(params) = thread.params, case var .object(config) = params["config"] else { return thread }
        params["baseInstructions"] = .string(RecentConversationTitle.systemPrompt)
        for key in ["include_permissions_instructions", "include_apps_instructions",
                    "include_collaboration_mode_instructions", "include_environment_context"] {
            config[key] = .bool(false)
        }
        config["project_doc_max_bytes"] = .integer(0)
        config["skills.include_instructions"] = .bool(false)
        config["features.memories"] = .bool(false)
        for name in mcpServers where !name.contains(".") {
            config["mcp_servers.\(name).enabled"] = .bool(false)
        }
        params["config"] = .object(config)
        return CodexRPCRequest(id: id, method: "thread/start", params: .object(params))
    }

    static func readConfig(id: Int64, folder: URL) -> CodexRPCRequest {
        CodexRPCRequest(id: id, method: "config/read", params: .object([
            "cwd": .string(CodexProtocol.folderPath(folder, posixPath: folder.standardizedFileURL.path(percentEncoded: false)))
        ]))
    }

    static func mcpServerNames(fromConfig result: JSONValue?) -> [String] {
        guard case let .object(servers)? = result?["config"]?["mcp_servers"] else { return [] }
        return servers.filter { $0.value["enabled"]?.boolValue != false }.map(\.key).sorted()
    }

    static func startTurn(id: Int64, threadID: String, request: String) -> CodexRPCRequest {
        startTurn(id: id, threadID: threadID, prompt: prompt(for: request))
    }

    static func startTurn(id: Int64, threadID: String, prompt: String) -> CodexRPCRequest {
        CodexRPCRequest(
            id: id,
            method: "turn/start",
            params: .object([
                "threadId": .string(threadID),
                "input": .array([CodexUserInput.text(prompt).jsonValue]),
                "outputSchema": .object([
                    "type": .string("object"),
                    "properties": .object(["title": .object(["type": .string("string")])]),
                    "required": .array([.string("title")]),
                    "additionalProperties": .bool(false)
                ])
            ])
        )
    }

    static func unsubscribe(id: Int64, threadID: String) -> CodexRPCRequest {
        CodexRPCRequest(
            id: id,
            method: "thread/unsubscribe",
            params: .object(["threadId": .string(threadID)])
        )
    }

    static func prompt(for request: String) -> String {
        """
        Name the coding task that begins with the request below. Answer only through the title \
        field: plain text in the language of the request, at most 36 characters and about five \
        words, leading with what is being done. Keep ticket references such as ABC-123 as written. \
        Leave out quotes, Markdown, and closing punctuation. Do not carry out the request.

        Request:
        \(request.prefix(requestCharacterLimit))
        """
    }

    static func request(from inputs: [CodexUserInput]) -> String? {
        let text = inputs.compactMap { input -> String? in
            guard case let .text(text, _) = input else { return nil }
            return text
        }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || HarnessSwitchContext.begins(text) ? nil : TaskMessage.parse(text)?.body ?? text
    }

    static func title(fromFinalMessage message: String?) -> String? {
        guard let data = message?.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return SessionTitleProjection.normalizedProviderTitle(value["title"]?.stringValue)
    }
}
