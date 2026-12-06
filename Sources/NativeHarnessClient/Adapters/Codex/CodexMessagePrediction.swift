import Foundation

enum CodexMessagePrediction {
    static let requestMethod = "thread/prediction/request"
    static let updatedMethod = "thread/prediction/updated"
    static let source = "composer_predictions"
    static let liveTrigger = "live"
    static let timeout: Duration = .seconds(30)
    static let preferredEffort = "low"

    static func supportsForkMode(appServerVersion: String?) -> Bool {
        guard let appServerVersion, let version = HarnessRuntimeVersion(appServerVersion) else { return false }
        let core = (version.major, version.minor, version.patch)
        if core != (0, 162, 0) { return core > (0, 162, 0) }
        guard let prerelease = version.prerelease else { return true }
        guard prerelease.hasPrefix("alpha."), let number = Int(prerelease.dropFirst("alpha.".count)) else { return false }
        return number >= 20
    }

    static func appServerVersion(fromUserAgent userAgent: String?) -> String? {
        guard let first = userAgent?.split(separator: " ").first,
              let slash = first.firstIndex(of: "/") else { return nil }
        let version = String(first[first.index(after: slash)...])
        return HarnessRuntimeVersion(version) == nil ? nil : version
    }

    static func request(id: Int64, threadID: String, sourceTurnID: String) -> CodexRPCRequest {
        CodexRPCRequest(id: id, method: requestMethod, params: .object([
            "threadId": .string(threadID),
            "sourceTurnId": .string(sourceTurnID)
        ]))
    }

    static func isUnimplemented(_ failure: CodexRPCRequestFailure) -> Bool {
        let code = failure.payload["code"]
        let message = failure.payload["message"]?.stringValue ?? ""
        return code == .integer(-32601) || (code == .integer(-32600) && message.contains("unknown variant"))
    }

    struct Update: Equatable, Sendable {
        enum Result: Equatable, Sendable {
            case completed(text: String?)
            case failed
        }

        let threadID: String
        let sourceTurnID: String
        let result: Result
    }

    static func update(from params: JSONValue?) -> Update? {
        guard let threadID = params?["threadId"]?.stringValue,
              let sourceTurnID = params?["sourceTurnId"]?.stringValue,
              let result = params?["result"] else { return nil }
        switch result["type"]?.stringValue {
        case "completed":
            return Update(threadID: threadID, sourceTurnID: sourceTurnID,
                          result: .completed(text: result["text"]?.stringValue))
        case "failed":
            return Update(threadID: threadID, sourceTurnID: sourceTurnID, result: .failed)
        default:
            return nil
        }
    }

    static func forkThread(id: Int64, threadID: String) -> CodexRPCRequest {
        CodexRPCRequest(id: id, method: "thread/fork", params: .object([
            "threadId": .string(threadID),
            "experimentalPredictionMode": .bool(true),
            "ephemeral": .bool(true),
            "excludeTurns": .bool(true),
            "threadSource": .string(source)
        ]))
    }

    static func startTurn(id: Int64, forkThreadID: String, sourceThreadID: String, sourceTurnID: String,
                          effort: String?, clientUserMessageID: String = UUID().uuidString) -> CodexRPCRequest {
        var params: [String: JSONValue] = [
            "threadId": .string(forkThreadID),
            "turnTrigger": .string(source),
            "responsesapiClientMetadata": .object([
                "prediction_source_thread_id": .string(sourceThreadID),
                "prediction_source_turn_id": .string(sourceTurnID),
                "prediction_trigger": .string(liveTrigger)
            ]),
            "clientUserMessageId": .string(clientUserMessageID),
            "input": .array([CodexUserInput.text(prompt).jsonValue])
        ]
        if let effort { params["effort"] = .string(effort) }
        return CodexRPCRequest(id: id, method: "turn/start", params: .object(params))
    }

    static func effort(for model: CodexModelOption?) -> String? {
        model?.supportedReasoningEfforts.contains(preferredEffort) == true ? preferredEffort : nil
    }

    static let responseSchema = #"{"type":"object","properties":{"suggestion":{"type":["string","null"]}},"required":["suggestion"],"additionalProperties":false}"#

    static let prompt = """
        Predict the next message the user will type into the composer of this conversation, now \
        that your last reply has ended. Write it as the user would send it to you: in the language \
        and tone the user writes in, one short line of at most about 15 words, an instruction or \
        question, not an answer. Prefer the natural next step of the work under way, such as \
        checking a result, continuing, or asking for a change. Use null when no next message is \
        clearly likely. This turn only predicts: make 0 tool calls, run nothing, and do not continue \
        the work.

        Return only JSON matching this schema: \(responseSchema).
        """

    static func suggestion(fromFinalMessage message: String?) -> String? {
        guard let data = message?.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return NextMessageSuggestionText.normalized(value["suggestion"]?.stringValue)
    }

    static let quietItemTypes: Set<String> = [
        "userMessage", "hookPrompt", "agentMessage", "plan", "reasoning", "contextCompaction"
    ]
}
