import Foundation

enum BrowserDevToolsMessage: Equatable, Sendable {
    case text(String)
    case decoded(JSONValue)

    var value: JSONValue? {
        switch self {
        case .text(let text): try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        case .decoded(let value): value
        }
    }

    var decoded: BrowserDevToolsMessage {
        guard case .text = self, let value else { return self }
        return .decoded(value)
    }
}

extension BrowserDevToolsMessage: Codable {
    init(from decoder: Decoder) throws {
        self = .text(try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let text): try container.encode(text)
        case .decoded(let value): try container.encode(String(decoding: JSONEncoder().encode(value), as: UTF8.self))
        }
    }
}

extension BrowserDevToolsMessage: ExpressibleByStringInterpolation {
    init(stringLiteral value: String) {
        self = .text(value)
    }
}

extension BrowserHostEvent {
    var withDecodedDevToolsMessage: BrowserHostEvent {
        guard case .devTools(let tab, let message) = self else { return self }
        return .devTools(tab: tab, message: message.decoded)
    }
}
