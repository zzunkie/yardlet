import Foundation

package enum AgentToolEnvironment {
    package static let serverName = "yardlet"
    package static let executableName = "yardlet-mcp"
    package static let endpoint = "YARDLET_TOOLS_SOCKET"
    package static let token = "YARDLET_TOOLS_TOKEN"
    package static let session = "YARDLET_TOOLS_SESSION"
    package static let appProcess = "YARDLET_TOOLS_APP_PID"
    package static let services = "YARDLET_TOOLS_SERVICES"
    package static let codeModeHint = "YARDLET_TOOLS_CODE_MODE"
    package static let computerUseHint = "YARDLET_TOOLS_COMPUTER_USE"

    package static func services(in environment: [String: String]) -> [String] {
        (environment[services] ?? "").split(separator: "\n").map(String.init)
    }

    package static func codeMode(in environment: [String: String]) -> Bool {
        environment[codeModeHint] == "1"
    }

    package static func computerUse(in environment: [String: String]) -> Bool {
        environment[computerUseHint] == "1"
    }
}

package enum AgentToolTimeLimits {
    package static let connectorCall: Duration = .seconds(150)
}

package struct AgentToolCall: Codable, Equatable, Sendable {
    package static let listMethod = "tools/list"
    package static let watchMethod = "tools/watch"

    package var token: String
    package var session: String
    package var tool: String
    package var arguments: ToolJSON
    package var method: String?

    package init(token: String, session: String, tool: String, arguments: ToolJSON, method: String? = nil) {
        self.token = token
        self.session = session
        self.tool = tool
        self.arguments = arguments
        self.method = method
    }
}

package struct AgentToolList: Codable, Equatable, Sendable {
    package var tools: [ToolJSON]
    package var fingerprint: String?
    package var released: Bool

    package init(tools: [ToolJSON], fingerprint: String? = nil, released: Bool = false) {
        self.tools = tools
        self.fingerprint = fingerprint
        self.released = released
    }

    private enum CodingKeys: String, CodingKey { case tools, fingerprint, released }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tools = try container.decode([ToolJSON].self, forKey: .tools)
        fingerprint = try container.decodeIfPresent(String.self, forKey: .fingerprint)
        released = try container.decodeIfPresent(Bool.self, forKey: .released) ?? false
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tools, forKey: .tools)
        try container.encodeIfPresent(fingerprint, forKey: .fingerprint)
        if released { try container.encode(true, forKey: .released) }
    }
}

package enum AgentToolListWatching {
    package static let hold: Duration = .seconds(60)
    package static let firstWatchDelay: Duration = .seconds(3)

    package static func fingerprint(of tools: [ToolJSON]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(tools)) ?? Data()
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex + "-\(tools.count)"
    }
}

package struct AgentToolListWatchReply: Codable, Equatable, Sendable {
    package var changed: Bool
    package var released: Bool

    package init(changed: Bool, released: Bool = false) {
        self.changed = changed
        self.released = released
    }

    private enum CodingKeys: String, CodingKey { case changed, released }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        changed = try container.decode(Bool.self, forKey: .changed)
        released = try container.decodeIfPresent(Bool.self, forKey: .released) ?? false
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(changed, forKey: .changed)
        if released { try container.encode(true, forKey: .released) }
    }
}

package enum AgentToolContent: Codable, Equatable, Sendable {
    case text(String)
    case image(data: String, mimeType: String)
    case json(ToolJSON)
}

package struct AgentToolResult: Codable, Equatable, Sendable {
    package var content: [AgentToolContent]
    package var isError: Bool
    package var structuredContent: ToolJSON?

    package init(content: [AgentToolContent], isError: Bool = false, structuredContent: ToolJSON? = nil) {
        self.content = content
        self.isError = isError
        self.structuredContent = structuredContent
    }

    package static func text(_ text: String) -> AgentToolResult {
        AgentToolResult(content: [.text(text)])
    }

    package static func error(_ message: String) -> AgentToolResult {
        AgentToolResult(content: [.text(message)], isError: true)
    }

    package var text: String {
        content.compactMap { content -> String? in
            switch content {
            case .text(let text): text
            case .json(let item): item["type"]?.stringValue == "text" ? item["text"]?.stringValue : nil
            case .image: nil
            }
        }.joined(separator: "\n")
    }
}

package enum AgentToolFraming {
    package static let maximumCallLength = 4 * 1024 * 1024
    package static let maximumResultLength = 64 * 1024 * 1024

    package static func frame<T: Encodable>(_ message: T) throws -> Data {
        frame(body: try JSONEncoder().encode(message))
    }

    package static func frame(body: Data) -> Data {
        var length = UInt32(body.count).bigEndian
        var data = Data(bytes: &length, count: 4)
        data.append(body)
        return data
    }

    package static func length(ofHeader header: Data) -> Int {
        header.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
    }
}
