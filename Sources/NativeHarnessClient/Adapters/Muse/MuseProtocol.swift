import Foundation

enum MuseApprovalMode {
    static let optionID = "approvalMode"
    static let onRequest = "onRequest"
    static let promptUnmatched = "promptUnmatched"
    static let denyUnmatched = "denyUnmatched"
    static let allowAll = "allowAll"
}

enum MuseProtocol {
    static func initialize(id: Int64) -> JSONValue {
        return request(
            id: id,
            method: "initialize",
            params: .object([
                "clientInfo": .object([
                    "name": .string("yardlet"),
                    "version": .string("0.1.0")
                ])
            ])
        )
    }

    static var initialized: JSONValue {
        notification(method: "initialized")
    }

    static func startSession(
        id: Int64,
        commandID: String,
        workspaceURL: URL
    ) -> JSONValue {
        request(
            id: id,
            method: "session/start",
            params: .object([
                "commandId": .string(commandID),
                "workspaceRoot": .string(workspaceURL.standardizedFileURL.programPath)
            ])
        )
    }

    static func resumeSession(
        id: Int64,
        commandID: String,
        providerSessionID: String
    ) -> JSONValue {
        request(
            id: id,
            method: "session/resume",
            params: .object([
                "commandId": .string(commandID),
                "sessionId": .string(providerSessionID)
            ])
        )
    }

    static func startTurn(
        id: Int64,
        commandID: String,
        providerSessionID: String,
        prompt: String,
        images: [HarnessUserInput.EncodedImage] = [],
        reasoningEffort: String? = nil
    ) -> JSONValue {
        var input: [JSONValue] = []
        if images.isEmpty || !prompt.isEmpty {
            input.append(.object([
                "type": .string("text"),
                "text": .string(prompt)
            ]))
        }
        input += images.map { image in
            .object([
                "type": .string("image"),
                "base64Data": .string(image.base64Data),
                "mediaType": .string(image.mimeType)
            ])
        }
        var params: [String: JSONValue] = [
            "commandId": .string(commandID),
            "sessionId": .string(providerSessionID),
            "input": .array(input)
        ]
        if let reasoningEffort {
            params["reasoningEffort"] = .string(reasoningEffort)
        }
        return request(
            id: id,
            method: "turn/start",
            params: .object(params)
        )
    }

    static func listModels(id: Int64, providerSessionID: String) -> JSONValue {
        request(
            id: id,
            method: "model/list",
            params: .object(["sessionId": .string(providerSessionID)])
        )
    }

    static func setModel(
        id: Int64,
        commandID: String,
        providerSessionID: String,
        providerID: String,
        profileID: String?,
        modelID: String,
        displayLabel: String?
    ) -> JSONValue {
        var model: [String: JSONValue] = [
            "providerId": .string(providerID),
            "modelId": .string(modelID)
        ]
        if let profileID { model["profileId"] = .string(profileID) }
        if let displayLabel { model["displayLabel"] = .string(displayLabel) }
        return request(
            id: id,
            method: "session/setModel",
            params: .object([
                "commandId": .string(commandID),
                "sessionId": .string(providerSessionID),
                "model": .object(model)
            ])
        )
    }

    static func setApprovalMode(
        id: Int64,
        commandID: String,
        providerSessionID: String,
        mode: String
    ) -> JSONValue {
        request(
            id: id,
            method: "session/setApprovalMode",
            params: .object([
                "commandId": .string(commandID),
                "sessionId": .string(providerSessionID),
                "mode": .string(mode)
            ])
        )
    }

    static func compactSession(
        id: Int64,
        commandID: String,
        providerSessionID: String
    ) -> JSONValue {
        request(
            id: id,
            method: "session/compact",
            params: .object([
                "commandId": .string(commandID),
                "sessionId": .string(providerSessionID)
            ])
        )
    }

    static func interruptTurn(
        id: Int64,
        commandID: String,
        providerSessionID: String,
        turnID: String?
    ) -> JSONValue {
        var params: [String: JSONValue] = [
            "commandId": .string(commandID),
            "sessionId": .string(providerSessionID)
        ]
        if let turnID {
            params["turnId"] = .string(turnID)
        }
        return request(id: id, method: "turn/interrupt", params: .object(params))
    }

    static func decideApproval(
        id: Int64,
        commandID: String,
        providerSessionID: String,
        approvalID: String,
        sourceIndex: Int64,
        choiceID: String
    ) -> JSONValue {
        request(
            id: id,
            method: "approval/decide",
            params: .object([
                "commandId": .string(commandID),
                "sessionId": .string(providerSessionID),
                "approvalId": .string(approvalID),
                "requirementId": .object([
                    "approvalId": .string(approvalID),
                    "sourceIndex": .integer(sourceIndex)
                ]),
                "choiceId": .string(choiceID)
            ])
        )
    }

    static func answerUserInput(
        id: Int64,
        commandID: String,
        providerSessionID: String,
        userInputID: String,
        answers: [JSONValue]
    ) -> JSONValue {
        request(
            id: id,
            method: "userInput/answer",
            params: .object([
                "commandId": .string(commandID),
                "sessionId": .string(providerSessionID),
                "userInputId": .string(userInputID),
                "answers": .array(answers)
            ])
        )
    }

    static func cancelUserInput(
        id: Int64,
        commandID: String,
        providerSessionID: String,
        userInputID: String,
        reason: String
    ) -> JSONValue {
        request(
            id: id,
            method: "userInput/cancel",
            params: .object([
                "commandId": .string(commandID),
                "sessionId": .string(providerSessionID),
                "userInputId": .string(userInputID),
                "reason": .string(reason)
            ])
        )
    }

    static func readUsage(id: Int64) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": .integer(id),
            "method": .string("usage/read")
        ])
    }

    static func acknowledgeServerRequest(id: JSONValue) -> JSONValue {
        response(id: id, result: .object([:]))
    }

    static func cannotPresent(id: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .integer(-32602),
                "message": .string("Yardlet cannot present this request")
            ])
        ])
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

    private static func request(id: Int64, method: String, params: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": .integer(id),
            "method": .string(method),
            "params": params
        ])
    }

    private static func notification(method: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "method": .string(method)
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

struct MuseReasoningDelta: Equatable, Sendable {
    static let partSeparator = "\n\n"

    let summaryPart: Int?
    let text: String
}

struct MuseUserInputPrompt: Equatable, Sendable {
    struct Question: Equatable, Sendable {
        let id: String
        let question: PermissionQuestion
    }

    let userInputID: String
    let title: String
    let questions: [Question]

    var permissionRequest: PermissionRequest {
        PermissionRequest(
            id: userInputID,
            title: title,
            detail: nil,
            command: nil,
            structured: .questions(questions.map(\.question))
        )
    }

    func wireAnswers(for answers: [PermissionQuestionAnswer]) -> [JSONValue]? {
        var result: [JSONValue] = []
        for entry in questions {
            let offered = Set(entry.question.options.map(\.label))
            let picked = answers
                .first { $0.question == entry.question.question }?
                .selectedLabels
                .filter(offered.contains) ?? []
            if entry.question.allowsMultipleSelections {
                guard !picked.isEmpty else { return nil }
                result.append(.object([
                    "questionId": .string(entry.id),
                    "selectedLabels": .array(picked.map(JSONValue.string))
                ]))
            } else {
                guard picked.count == 1 else { return nil }
                result.append(.object([
                    "questionId": .string(entry.id),
                    "selectedLabel": .string(picked[0])
                ]))
            }
        }
        return result
    }
}

struct MuseEventProjector: Sendable {
    func assistantDelta(from params: JSONValue, itemKind: String?) -> String? {
        let field = params["field"]?.stringValue ?? "text"
        guard field == "text", itemKind == nil || itemKind == "agentMessage" else {
            return nil
        }
        return params["delta"]?.stringValue
    }

    func assistantCompletion(from item: JSONValue) -> String? {
        guard item["kind"]?.stringValue == "agentMessage" else { return nil }
        return item["text"]?.stringValue ?? ""
    }

    func reasoningDelta(from params: JSONValue, itemKind: String?) -> MuseReasoningDelta? {
        guard let delta = params["delta"]?.stringValue else { return nil }
        let field = params["field"]?.stringValue ?? "text"
        if field.hasPrefix(Self.summaryFieldPrefix),
           let part = Int(field.dropFirst(Self.summaryFieldPrefix.count)), part >= 0,
           itemKind == nil || itemKind == "reasoning" {
            return MuseReasoningDelta(summaryPart: part, text: delta)
        }
        guard itemKind == "reasoning", field == "text" else { return nil }
        return MuseReasoningDelta(summaryPart: nil, text: delta)
    }

    func reasoningCompletion(from item: JSONValue) -> String? {
        guard item["kind"]?.stringValue == "reasoning" else { return nil }
        let summary = (item["summary"]?.arrayValue ?? [])
            .compactMap(\.stringValue)
            .filter { !$0.isEmpty }
        if !summary.isEmpty {
            return summary.joined(separator: MuseReasoningDelta.partSeparator)
        }
        return item["text"]?.stringValue ?? ""
    }

    private static let summaryFieldPrefix = "summary."

    func usage(fromTokenUsage params: JSONValue) -> HarnessProtocolUsage? {
        let cumulative = params["cumulative"]
        let promptTokens = unsigned(cumulative?["promptTokens"])
        let outputTokens = unsigned(cumulative?["outputTokens"])
        guard promptTokens != nil || outputTokens != nil else { return nil }
        return HarnessProtocolUsage(
            inputTokens: promptTokens,
            cachedInputTokens: nil,
            outputTokens: outputTokens,
            reasoningTokens: nil,
            totalCostUSD: nil,
            contextWindowTokens: nil,
            contextUsedTokens: nil,
            extensionValues: [:]
        )
    }

    func usage(fromContextUsage params: JSONValue) -> HarnessProtocolUsage? {
        guard let usedTokens = unsigned(params["usedTokens"]) else { return nil }
        return HarnessProtocolUsage(
            inputTokens: nil,
            cachedInputTokens: nil,
            outputTokens: nil,
            reasoningTokens: nil,
            totalCostUSD: nil,
            contextWindowTokens: unsigned(params["windowTokens"]),
            contextUsedTokens: usedTokens,
            extensionValues: [:]
        )
    }

    private func unsigned(_ value: JSONValue?) -> UInt64? {
        value?.unsignedCount
    }

    func activity(from item: JSONValue, fallback: HarnessActivity? = nil) -> HarnessActivity? {
        guard let itemID = item["itemId"]?.stringValue ?? fallback?.id,
              let kind = item["kind"]?.stringValue ?? fallback?.kind,
              kind != "userMessage",
              kind != "agentMessage",
              kind != "reasoning" else { return nil }
        let summary = item["fallbackText"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let cardTitle = item["tool"]?.stringValue.map(title(for:))
            ?? summary
            ?? fallback?.title
            ?? title(for: kind)
        let output = item["visibleOutput"]?.readableText
            ?? item["failureReason"]?.stringValue
            ?? item["text"]?.stringValue
        return HarnessActivity(
            id: itemID,
            kind: kind,
            title: cardTitle,
            detail: item["visibleOutput"]?.stringValue
                ?? item["failureReason"]?.stringValue
                ?? item["args"]?.stringValue
                ?? item["text"]?.stringValue
                ?? fallback?.detail,
            outcome: item["status"]?.stringValue == "failed" ? .failed : nil,
            input: item["args"]?.readableText ?? fallback?.input,
            output: output ?? fallback?.output
        )
    }

    func updatedActivity(
        from params: JSONValue,
        fallback: HarnessActivity
    ) -> HarnessActivity? {
        let field = params["field"]?.stringValue ?? "text"
        guard field == "output", let delta = params["delta"]?.stringValue else {
            return nil
        }
        return HarnessActivity(
            id: fallback.id,
            kind: fallback.kind,
            title: fallback.title,
            detail: (fallback.detail ?? "") + delta,
            outcome: fallback.outcome,
            input: fallback.input,
            output: (fallback.output ?? "") + delta,
            diff: fallback.diff
        )
    }

    func permissionRequest(from params: JSONValue) -> PermissionRequest? {
        guard let approvalID = params["approvalId"]?.stringValue else { return nil }
        let toolName = params["toolName"]?.stringValue ?? L10n.string("Approve tool call")
        let subject = params["subject"]
        let detail = [
            subject?["kind"]?.stringValue,
            subject?["path"]?.stringValue,
            subject?["host"]?.stringValue
        ].compactMap { $0 }.joined(separator: " · ")
        let actions: [PermissionRequestAction] = params["availableChoices"]?.arrayValue?.compactMap { choice -> PermissionRequestAction? in
            guard let choiceID = choice["choiceId"]?.stringValue,
                  let decisionName = choice["decision"]?.stringValue,
                  let decision = permissionDecision(for: decisionName) else { return nil }
            return PermissionRequestAction(
                id: choiceID,
                label: choice["label"]?.stringValue ?? choiceID,
                decision: decision,
                kind: decisionName
            )
        } ?? []
        return PermissionRequest(
            id: approvalID,
            title: title(for: toolName),
            detail: detail.isEmpty ? params["rawArgs"]?.stringValue : detail,
            command: subject?["command"]?.stringValue,
            actions: actions
        )
    }

    func userInputPrompt(from params: JSONValue) -> MuseUserInputPrompt? {
        guard let userInputID = params["userInputId"]?.stringValue, !userInputID.isEmpty,
              let entries = params["questions"]?.arrayValue, !entries.isEmpty else { return nil }
        var questions: [MuseUserInputPrompt.Question] = []
        for entry in entries {
            guard let id = entry["id"]?.stringValue, !id.isEmpty,
                  let text = entry["question"]?.stringValue, !text.isEmpty,
                  !questions.contains(where: { $0.question.question == text }) else { return nil }
            let mode = entry["selection"]?["mode"]?.stringValue
            guard mode == "single" || mode == "multiple" else { return nil }
            let options = (entry["options"]?.arrayValue ?? []).compactMap { option in
                option["label"]?.stringValue.flatMap { label in
                    label.isEmpty ? nil : PermissionQuestionOption(
                        label: label,
                        description: option["description"]?.stringValue
                    )
                }
            }
            guard !options.isEmpty else { return nil }
            questions.append(MuseUserInputPrompt.Question(
                id: id,
                question: PermissionQuestion(
                    question: text,
                    header: entry["header"]?.stringValue,
                    options: options,
                    allowsMultipleSelections: mode == "multiple",
                    requiresAnswer: true
                )
            ))
        }
        let toolName = params["toolName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        return MuseUserInputPrompt(
            userInputID: userInputID,
            title: toolName.map(title(for:)) ?? L10n.string("Question"),
            questions: questions
        )
    }

    func permissionDecision(for MSPDecision: String) -> PermissionDecision? {
        if MSPDecision == "approved"
            || MSPDecision == "approvedForSession"
            || MSPDecision == "approvedPolicyAmendment" {
            return .allow
        }
        if MSPDecision == "denied"
            || MSPDecision == "deniedPolicyAmendment"
            || MSPDecision == "timedOut"
            || MSPDecision == "abort" {
            return .deny
        }
        return nil
    }

    private func title(for value: String) -> String {
        value
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { word in
                guard let first = word.first else { return "" }
                return first.uppercased() + word.dropFirst()
            }
            .joined(separator: " ")
    }
}
