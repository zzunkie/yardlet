import Foundation

struct DotsInputRequest: Equatable, Sendable {
    let requestID: String
    let threadID: String
    let turnID: String?
    let status: String?
    let params: JSONValue
    let kind: Kind
    var expiresAt: Date?

    enum Kind: Equatable, Sendable {
        case form(CodexMCPElicitationForm, variant: FormVariant)
        case approval(DotsApproval)
        case unsupported(DotsUnsupportedRequest)
    }

    enum FormVariant: Equatable, Sendable { case ordinary, openAIForm, legacyOpenAIForm }

    var isClosedByMessage: Bool { status == "resolved" || status == "expired" }

    init?(_ value: JSONValue) {
        guard let request = value["request_id"]?.stringValue, !request.trimmed.isEmpty,
              let thread = value["thread_id"]?.stringValue, !thread.trimmed.isEmpty,
              let params = value["params"], case .object = params else { return nil }
        let turn: String?
        switch value["turn_id"] {
        case nil, .null?: turn = nil
        case let .string(text)? where !text.trimmed.isEmpty: turn = text
        default: return nil
        }
        guard params["threadId"]?.stringValue == thread else { return nil }
        switch params["turnId"] {
        case nil, .null?: break
        case let .string(text)? where text == turn: break
        default: return nil
        }
        requestID = request
        threadID = thread
        turnID = turn
        status = value["status"]?.stringValue
        self.params = params
        kind = Self.classify(params)
        expiresAt = Self.date(value["expires_at"]) ?? Self.date(params["_meta"]?["expires_at"])
    }

    private static func date(_ value: JSONValue?) -> Date? {
        switch value {
        case let .string(text)?:
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = text.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
            return formatter.date(from: text)
        case let .integer(number)?:
            return Date(timeIntervalSince1970: number > 100_000_000_000 ? Double(number) / 1000 : Double(number))
        case let .number(number)? where number.isFinite:
            return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number)
        default:
            return nil
        }
    }

    func key(accountID: String, userID: String, roomID: String) -> DotsResponseKey {
        .init(accountID: accountID, userID: userID, roomID: roomID, threadID: threadID, turnID: turnID, requestID: requestID)
    }

    private static func classify(_ params: JSONValue) -> Kind {
        let meta = params["_meta"]
        let message = params["message"]?.stringValue
        let unrecognized = Kind.unsupported(.init(reason: .unrecognized, message: message))
        if meta?["openai/location"] != nil { return .unsupported(.init(reason: .location, message: message)) }
        let mode = params["mode"]?.stringValue
        let approvalKind: String? = if case let .string(kind)? = meta?["codex_approval_kind"] { kind } else { nil }
        if mode == "openai/userVerification" {
            return .unsupported(.init(reason: .userVerification, message: params["title"]?.stringValue,
                                      detail: params["description"]?.stringValue))
        }
        if approvalKind == "browser_auth" {
            return mode == nil || mode == "form" ? .unsupported(.init(reason: .browserSignIn, message: message)) : unrecognized
        }
        switch mode {
        case "url":
            return .unsupported(.init(reason: .link, message: message, link: params["url"]?.stringValue))
        case "openaiForm", "openai/form":
            if approvalKind != nil { return .unsupported(.init(reason: .unknownApproval, message: message)) }
            guard params["serverName"]?.stringValue != nil, message != nil,
                  meta?["openai/confirmation"] == nil, let schema = params["requestedSchema"],
                  case let .success(form) = CodexMCPElicitationForm.parse(schema) else {
                return .unsupported(.init(reason: .openAIForm, message: message))
            }
            return .form(form, variant: mode == "openaiForm" ? .openAIForm : .legacyOpenAIForm)
        case nil, "form":
            break
        default:
            return unrecognized
        }
        guard let text = message, params["serverName"]?.stringValue != nil,
              let schema = params["requestedSchema"], schema["type"]?.stringValue == "object",
              case let .object(properties)? = schema["properties"] else { return unrecognized }
        let isEmpty = properties.isEmpty && (schema["required"]?.arrayValue ?? []).isEmpty
        switch approvalKind {
        case "wallet_enrollment": return .unsupported(.init(reason: .wallet, message: message))
        case "tool_suggestion", "mcp_tool_call": if !isEmpty { return unrecognized }
        case "browser_email_otp": return .unsupported(.init(reason: .emailCode, message: message))
        default: break
        }
        let presentation = DotsApproval.Presentation(meta)
        let sites = DotsSitesDatabaseApproval.recognize(params)
        if let approval = DotsApproval.tool(params: params, message: text, sites: sites, presentation: presentation) {
            return .approval(approval)
        }
        switch approvalKind {
        case "tool_suggestion":
            return .unsupported(.init(reason: .toolSetup, message: meta?["tool_name"]?.stringValue ?? message,
                                      detail: meta?["suggest_reason"]?.stringValue))
        case "mcp_tool_call":
            return .unsupported(.init(reason: .unknownApproval, message: message))
        case .some:
            return .unsupported(.init(reason: .unknownApproval, message: message))
        case nil:
            break
        }
        if let approval = DotsApproval.browser(params: params, message: text, isEmpty: isEmpty, presentation: presentation) {
            return .approval(approval)
        }
        if meta?["openai/elicitation"] != nil { return .unsupported(.init(reason: .openAIForm, message: message)) }
        if meta?["openai/confirmation"] != nil { return .unsupported(.init(reason: .form, message: message)) }
        if isEmpty {
            guard !text.trimmed.isEmpty else { return unrecognized }
            return .approval(.init(family: .generic, message: text, presentation: presentation))
        }
        switch CodexMCPElicitationForm.parse(schema) {
        case let .success(form): return .form(form, variant: .ordinary)
        case .failure: return .unsupported(.init(reason: .form, message: message))
        }
    }
}

struct DotsUnsupportedRequest: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case location, userVerification, link, openAIForm, form, wallet, browserSignIn, emailCode, toolSetup
        case unknownApproval, unrecognized
    }
    let reason: Reason
    var message: String?
    var detail: String?
    var link: String?
}

struct DotsApproval: Equatable, Sendable {
    enum Family: Equatable, Sendable { case generic, tool }
    enum Persist: String, Equatable, Sendable, CaseIterable { case session, always }

    struct Detail: Equatable, Sendable {
        let name: String
        let value: String
        var key: String? = nil
    }

    struct Presentation: Equatable, Sendable {
        var isHighRisk = false
        var subtitle: String?

        init(_ meta: JSONValue? = nil) {
            let risk = meta?["riskLevel"], subtitle = meta?["subtitle"]
            guard [nil, .null, .string("low"), .string("high")].contains(risk),
                  subtitle == nil || subtitle == .null || subtitle?.stringValue != nil else { return }
            isHighRisk = risk == .string("high")
            self.subtitle = subtitle?.stringValue
        }
    }

    let family: Family
    let message: String
    var presentation = Presentation()
    var persist: [Persist] = []
    var connectorName: String?
    var connectorID: String?
    var toolName: String?
    var rawToolName: String?
    var origin: String?
    var details: [Detail] = []
    var parameters: JSONValue?
    var isExecutionBound = false
    var approveDisabled = false

    func allow(_ persist: Persist? = nil) -> DotsInputResult? {
        guard !approveDisabled else { return nil }
        if let persist {
            guard !isExecutionBound, self.persist.contains(persist) else { return nil }
        }
        return .init(action: .accept, content: .object([:]),
                     meta: persist.map { .object(["persist": .string($0.rawValue)]) } ?? .null)
    }

    var deny: DotsInputResult {
        switch family {
        case .generic: .init(action: .decline, content: .null, meta: .null)
        case .tool: .init(action: .cancel, content: .null,
                          meta: .object(["codex_approval_cancellation_reason": .string("user")]))
        }
    }

    var cancel: DotsInputResult? {
        family == .generic ? .init(action: .cancel, content: .null, meta: .null) : nil
    }

    static func tool(params: JSONValue, message: String, sites: DotsSitesDatabaseApproval.Recognition?,
                     presentation: Presentation) -> DotsApproval? {
        let meta = params["_meta"]
        guard let valid = toolMetadata(meta) else {
            guard let sites else { return nil }
            return .init(family: .tool, message: message, presentation: presentation, toolName: sites.toolName,
                         rawToolName: sites.toolName, details: sites.details, isExecutionBound: true, approveDisabled: true)
        }
        var approval = DotsApproval(family: .tool, message: message, presentation: presentation)
        approval.connectorName = meta?["connector_name"]?.stringValue ?? valid.connectorID
        approval.connectorID = valid.connectorID
        approval.toolName = meta?["tool_title"]?.stringValue ?? meta?["tool_name"]?.stringValue
        approval.rawToolName = meta?["tool_name"]?.stringValue
        approval.parameters = valid.parameters
        approval.details = displayList(meta?["tool_params_display"]) ?? valid.parameters.objectValue.map(details) ?? []
        if let sites {
            approval.isExecutionBound = true
            approval.approveDisabled = sites.summary == nil
            if sites.summary != nil {
                approval.details = sites.details
                approval.presentation.isHighRisk = true
            }
        } else {
            approval.persist = valid.persist
        }
        return approval
    }

    static func browser(params: JSONValue, message: String, isEmpty: Bool, presentation: Presentation) -> DotsApproval? {
        let meta = params["_meta"]
        guard ["browser", "browser-use"].contains(params["serverName"]?.stringValue ?? ""), isEmpty,
              let persist = persistOffer(meta?["persist"]), !persist.isEmpty,
              let origin = meta?["origin"]?.stringValue, !origin.trimmed.isEmpty else { return nil }
        var approval = DotsApproval(family: .generic, message: message, presentation: presentation)
        approval.persist = persist
        approval.origin = origin
        approval.details = displayList(meta?["tool_params_display"]) ?? []
        return approval
    }

    private struct ToolMetadata { let connectorID: String; let parameters: JSONValue; let persist: [Persist] }

    private static func toolMetadata(_ meta: JSONValue?) -> ToolMetadata? {
        guard meta?["codex_approval_kind"]?.stringValue == "mcp_tool_call",
              let connector = meta?["connector_id"]?.stringValue,
              let parameters = meta?["tool_params"], case .object = parameters,
              let persist = persistOffer(meta?["persist"]) else { return nil }
        switch meta?["codex_request_type"] {
        case nil, .string("approval_request")?: break
        default: return nil
        }
        for name in ["connector_name", "tool_name", "tool_title"] {
            if let value = meta?[name], value.stringValue == nil { return nil }
        }
        return .init(connectorID: connector, parameters: parameters, persist: persist)
    }

    static func persistOffer(_ value: JSONValue?) -> [Persist]? {
        switch value {
        case nil: return []
        case let .string(raw)?: return Persist(rawValue: raw).map { [$0] }
        case let .array(items)? where (1...2).contains(items.count):
            let scopes = items.compactMap { $0.stringValue.flatMap(Persist.init(rawValue:)) }
            guard scopes.count == items.count else { return nil }
            return Persist.allCases.filter(scopes.contains)
        default: return nil
        }
    }

    private static func displayList(_ value: JSONValue?) -> [Detail]? {
        guard let rows = value?.arrayValue else { return nil }
        var details: [Detail] = []
        for row in rows {
            guard let name = row["name"]?.stringValue?.trimmed, !name.isEmpty, let value = row["value"] else { return nil }
            var label = name
            if let display = row["display_name"] {
                guard let text = display.stringValue?.trimmed, !text.isEmpty else { return nil }
                label = text
            }
            details.append(.init(name: label, value: DotsJSONText.plain(value), key: name))
        }
        return details
    }

    private static func details(_ object: [String: JSONValue]) -> [Detail] {
        object.keys.sorted().map { .init(name: $0, value: DotsJSONText.plain(object[$0]!), key: $0) }
    }
}

struct DotsInputResult: Equatable, Sendable {
    enum Action: String, Equatable, Sendable { case accept, decline, cancel }
    let action: Action
    let content: JSONValue
    let meta: JSONValue

    var json: JSONValue { .object(["action": .string(action.rawValue), "content": content, "_meta": meta]) }

    var persist: DotsApproval.Persist? { meta["persist"]?.stringValue.flatMap(DotsApproval.Persist.init(rawValue:)) }

    static func submit(_ form: CodexMCPElicitationForm, _ input: [String: CodexMCPElicitationFieldValue]) -> DotsInputResult? {
        form.content(input).map { .init(action: .accept, content: $0, meta: .null) }
    }

    static let decline = DotsInputResult(action: .decline, content: .null, meta: .null)
    static let cancel = DotsInputResult(action: .cancel, content: .null, meta: .null)
}

struct DotsRequestInspection: Equatable, Sendable {
    let request: JSONValue
    let canRespond: Bool
    let runtimeStatus: String?
    let fingerprint: String?

    init(_ value: JSONValue) throws {
        guard let request = value["elicitation"], case .object = request else { throw PersonalAgentFailure.invalidResponse }
        self.request = request
        canRespond = value["can_respond"] == .bool(true)
        runtimeStatus = value["runtime_status"]?.stringValue
        fingerprint = value["request_fingerprint"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }

    func matches(_ shown: DotsInputRequest) -> Bool {
        guard request["request_id"]?.stringValue == shown.requestID,
              request["thread_id"]?.stringValue == shown.threadID else { return false }
        let turn: String?? = switch request["turn_id"] {
        case nil, .null?: .some(nil)
        case let .string(text)?: .some(text)
        default: nil
        }
        return turn == .some(shown.turnID) && request["params"] == shown.params
    }

    var isAnswerable: Bool { canRespond && runtimeStatus == "pending" && fingerprint != nil }
    var isClosed: Bool { runtimeStatus == "resolved" || runtimeStatus == "expired" }
}

struct DotsOptionPicker: Equatable, Sendable {
    let options: [String]
    let selected: Int?

    init?(metadata: JSONValue?) {
        guard let picker = metadata?["option_picker"], let items = picker["options"]?.arrayValue, !items.isEmpty else {
            return nil
        }
        let options = items.compactMap(\.stringValue)
        guard options.count == items.count, options.allSatisfy({ !$0.trimmed.isEmpty }) else { return nil }
        switch picker["selected"] {
        case nil: selected = nil
        case let value?:
            guard let index = Self.integer(value), index >= -1, index < options.count else { return nil }
            selected = index
        }
        self.options = options
    }

    static func selection(_ metadata: JSONValue?) -> Int? {
        guard let value = metadata?["option_picker"]?["selection"], let index = integer(value), index >= 0 else { return nil }
        return index
    }

    private static func integer(_ value: JSONValue) -> Int? {
        switch value {
        case let .integer(number): Int(exactly: number)
        case let .number(number) where number.rounded() == number && abs(number) < 9.0e15: Int(number)
        default: nil
        }
    }
}

struct DotsResponseKey: Hashable, Sendable {
    let accountID: String
    let userID: String
    let roomID: String
    let threadID: String
    let turnID: String?
    let requestID: String

    var serialized: String {
        let parts: [JSONValue] = [.string(accountID), .string(userID), .string(roomID), .string(threadID),
                                  turnID.map(JSONValue.string) ?? .null, .string(requestID)]
        return String(decoding: try! JSONEncoder().encode(JSONValue.array(parts)), as: UTF8.self)
    }
}

struct DotsResponseAcknowledgement: Codable, Equatable, Sendable {
    let fingerprint: String
    let action: String
    let persist: String?
}

enum DotsResponseRecord: Equatable, Sendable {
    case claimed
    case acknowledged(DotsResponseAcknowledgement)

    struct Stored: Codable, Equatable {
        var version = 1
        var acknowledgement: DotsResponseAcknowledgement?
    }

    init?(_ stored: Stored) {
        guard stored.version == 1 else { return nil }
        self = stored.acknowledgement.map { .acknowledged($0) } ?? .claimed
    }
}

protocol DotsResponseJournal: AnyObject, Sendable {
    func record(for key: DotsResponseKey) throws -> DotsResponseRecord?
    func claim(_ key: DotsResponseKey) throws -> Bool
    func release(_ key: DotsResponseKey) throws
    func acknowledge(_ key: DotsResponseKey, _ acknowledgement: DotsResponseAcknowledgement) throws
}

enum DotsResponseJournalFailure: Error, Equatable { case missingClaim, unreadable }

final class DotsMemoryResponseJournal: DotsResponseJournal, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [DotsResponseKey: DotsResponseRecord] = [:]
    var fails = false

    init() {}

    func record(for key: DotsResponseKey) throws -> DotsResponseRecord? {
        try locked { records[key] }
    }

    func claim(_ key: DotsResponseKey) throws -> Bool {
        try locked {
            guard records[key] == nil else { return false }
            records[key] = .claimed
            return true
        }
    }

    func release(_ key: DotsResponseKey) throws {
        try locked {
            guard records[key] == .claimed else { throw DotsResponseJournalFailure.missingClaim }
            records[key] = nil
        }
    }

    func acknowledge(_ key: DotsResponseKey, _ acknowledgement: DotsResponseAcknowledgement) throws {
        try locked {
            guard let record = records[key] else { throw DotsResponseJournalFailure.missingClaim }
            if case .claimed = record { records[key] = .acknowledged(acknowledgement) }
        }
    }

    private func locked<Value>(_ body: () throws -> Value) throws -> Value {
        lock.lock()
        defer { lock.unlock() }
        guard !fails else { throw DotsResponseJournalFailure.unreadable }
        return try body()
    }
}

enum DotsJSONText {
    static func plain(_ value: JSONValue) -> String {
        if case let .string(text) = value { return text }
        return compact(value)
    }

    static func compact(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    static func pretty(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
