import Foundation
import YardletAgentTools

enum JSONValue: Codable, Equatable, Sendable, JSONTree {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        try self.init(jsonFrom: decoder)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case let .object(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case let .string(value):
            try container.encode(value)
        case let .integer(value):
            try container.encode(value)
        case let .number(value):
            try container.encode(value)
        case let .bool(value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    subscript(key: String) -> JSONValue? {
        guard case let .object(object) = self else { return nil }
        return object[key]
    }

    var stringValue: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }
}

struct CodexRPCRequest: Codable, Equatable, Sendable {
    let id: CodexRPCID
    let method: String
    let params: JSONValue

    init(id: Int64, method: String, params: JSONValue) {
        self.id = .integer(id)
        self.method = method
        self.params = params
    }
}

enum CodexRPCID: Codable, Equatable, Hashable, Sendable {
    case integer(Int64)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "RPC IDs must be an integer or string"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case let .integer(value):
            try container.encode(value)
        case let .string(value):
            try container.encode(value)
        }
    }
}

struct CodexRPCIncomingMessage: Codable, Equatable, Sendable {
    let id: CodexRPCID?
    let method: String?
    let params: JSONValue?
    let result: JSONValue?
    let error: JSONValue?
    let emittedAtMs: Int64?
}

extension CodexRPCIncomingMessage {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(CodexRPCID.self, forKey: .id)
        method = try container.decodeIfPresent(String.self, forKey: .method)
        params = try container.decodeIfPresent(JSONValue.self, forKey: .params)
        result = try container.decodeIfPresent(JSONValue.self, forKey: .result)
        error = try container.decodeIfPresent(JSONValue.self, forKey: .error)
        emittedAtMs = switch (try? container.decodeIfPresent(JSONValue.self, forKey: .emittedAtMs)) ?? nil {
        case let .integer(value)?: value
        case let .number(value)? where value.isFinite && abs(value) < 9.0e18: Int64(value)
        default: nil
        }
    }
}

struct CodexRPCRequestFailure: LocalizedError, Equatable, Sendable {
    let requestID: Int64
    let payload: JSONValue

    var errorDescription: String? {
        if CodexMessagePrediction.isUnimplemented(self) {
            return L10n.string("This version of Codex doesn't know what Yardlet asked for. Update Codex in Settings › CLI Updates.")
        }
        let message = (payload["message"]?.stringValue ?? payload.stringValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return message.flatMap { $0.isEmpty ? nil : $0 }
            ?? L10n.format("%@ could not complete the request", "Codex")
    }

    var isThreadWriterConflict: Bool {
        payload["message"]?.stringValue?.contains("already has an active writer") == true
    }

    var isArchivedThread: Bool {
        CodexThreadArchived.explains(payload["message"]?.stringValue ?? "")
    }

    var isNoActiveTurn: Bool {
        payload["message"]?.stringValue?.hasPrefix("no active turn") == true
    }

    var isNoOpenThread: Bool {
        payload["message"]?.stringValue?.hasPrefix(CodexUnsavedThread.missing) == true
    }

    var isNoArchivedThread: Bool {
        payload["message"]?.stringValue?.hasPrefix("no archived rollout found for thread id") == true
    }
}

enum CodexUnsavedThread {
    static let missing = "no rollout found for thread id"
    private static let isLoadedOnly = "is not materialized yet"

    static func explains(_ error: any Error) -> Bool {
        let message: String? = if let failure = error as? CodexRPCRequestFailure {
            failure.payload["message"]?.stringValue
        } else if case let HarnessAdapterError.invalidProviderEvent(message) = error {
            message
        } else {
            nil
        }
        return message.map {
            $0.hasPrefix(missing) || $0.hasPrefix("thread not loaded") || $0.contains(isLoadedOnly)
        } ?? false
    }
}

struct CodexThreadHeldElsewhere: LocalizedError, Equatable, Sendable {
    let providerMessage: String

    var errorDescription: String? {
        let notice = L10n.string(
            "This conversation is open in another Codex app, such as ChatGPT, so it cannot continue here. Quit that app, then send again."
        )
        return providerMessage.isEmpty ? notice : "\(notice)\n\n\(providerMessage)"
    }
}

struct CodexThreadArchived: LocalizedError, Equatable, Sendable {
    let providerMessage: String

    var errorDescription: String? {
        let notice = L10n.string(
            "This conversation was archived in Codex, so it cannot continue here. Unarchive it, then send again."
        )
        return "\(notice)\n\n\(providerMessage)"
    }

    static func explains(_ message: String) -> Bool {
        message.contains("codex unarchive")
    }
}

struct CodexRPCResponse: Codable, Equatable, Sendable {
    let id: CodexRPCID
    let result: JSONValue
}

struct CodexRPCErrorResponse: Codable, Equatable, Sendable {
    let id: CodexRPCID
    let error: JSONValue

    init(id: CodexRPCID, code: Int64, message: String, data: JSONValue? = nil) {
        self.id = id
        var payload: [String: JSONValue] = [
            "code": .integer(code),
            "message": .string(message)
        ]
        if let data {
            payload["data"] = data
        }
        error = .object(payload)
    }
}

struct CodexRPCCodec: Sendable {
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.encoder = encoder
        self.decoder = JSONDecoder()
    }

    func encodeLine(_ request: CodexRPCRequest) throws -> Data {
        var data = try encoder.encode(request)
        data.append(0x0A)
        return data
    }

    func encodeLine(_ response: CodexRPCResponse) throws -> Data {
        var data = try encoder.encode(response)
        data.append(0x0A)
        return data
    }

    func encodeLine(_ response: CodexRPCErrorResponse) throws -> Data {
        var data = try encoder.encode(response)
        data.append(0x0A)
        return data
    }

    func decodeLine(_ data: Data) throws -> CodexRPCIncomingMessage {
        let trimmed = data.drop(while: { $0 == 0x0A || $0 == 0x0D })
        return try decoder.decode(CodexRPCIncomingMessage.self, from: Data(trimmed))
    }
}
