import Foundation

package enum ToolJSON: Codable, Equatable, Sendable, JSONTree {
    case object([String: ToolJSON])
    case array([ToolJSON])
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case null

    package init(from decoder: Decoder) throws {
        try self.init(jsonFrom: decoder)
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    package subscript(key: String) -> ToolJSON? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    package var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    package var objectValue: [String: ToolJSON]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    package var arrayValue: [ToolJSON]? {
        guard case .array(let value) = self else { return nil }
        return value
    }
}
