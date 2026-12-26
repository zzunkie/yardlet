import Foundation
import YardletAgentTools

enum MCPAppTool {
    static let modelVisibility = "model"
    static let viewVisibility = "app"

    static func viewURI(of tool: ToolJSON?) -> String? {
        let meta = tool?["_meta"]
        let uri = meta?["ui"]?["resourceUri"]?.stringValue ?? meta?["ui/resourceUri"]?.stringValue
        guard let uri, uri.lowercased().hasPrefix("ui://"), uri.count > 5 else { return nil }
        return uri
    }

    static func visibility(of tool: ToolJSON?) -> Set<String> {
        guard let listed = tool?["_meta"]?["ui"]?["visibility"]?.arrayValue else {
            return [modelVisibility, viewVisibility]
        }
        return Set(listed.compactMap(\.stringValue))
    }

    static func isForModel(_ tool: ToolJSON?) -> Bool {
        visibility(of: tool).contains(modelVisibility)
    }

    static func isForViews(_ tool: ToolJSON?) -> Bool {
        visibility(of: tool).contains(viewVisibility)
    }

    static func removingViewMeta(from fields: inout [String: ToolJSON]) {
        guard var meta = fields["_meta"]?.objectValue else { return }
        meta["ui"] = nil
        meta["ui/resourceUri"] = nil
        fields["_meta"] = meta.isEmpty ? nil : .object(meta)
    }
}

enum MCPAppArguments {
    static func key(_ arguments: ToolJSON?) -> String {
        guard let arguments, arguments != .null else { return "{}" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(arguments) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func parse(_ text: String?) -> ToolJSON? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return .object([:]) }
        guard !text.isEmpty else { return .object([:]) }
        guard text.hasPrefix("{"), let value = try? JSONDecoder().decode(ToolJSON.self, from: Data(text.utf8)),
              value.objectValue != nil else { return nil }
        return value
    }
}

struct MCPAppCSP: Equatable, Sendable {
    var connectDomains: [String] = []
    var resourceDomains: [String] = []
    var frameDomains: [String] = []
    var baseURIDomains: [String] = []

    init(connectDomains: [String] = [], resourceDomains: [String] = [], frameDomains: [String] = [],
         baseURIDomains: [String] = []) {
        self.connectDomains = connectDomains.compactMap(Self.source)
        self.resourceDomains = resourceDomains.compactMap(Self.source)
        self.frameDomains = frameDomains.compactMap(Self.source)
        self.baseURIDomains = baseURIDomains.compactMap(Self.source)
    }

    init(_ json: ToolJSON?) {
        func list(_ key: String) -> [String] { json?[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        self.init(connectDomains: list("connectDomains"), resourceDomains: list("resourceDomains"),
                  frameDomains: list("frameDomains"), baseURIDomains: list("baseUriDomains"))
    }

    static func source(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespaces)
        while value.hasSuffix("/") { value.removeLast() }
        let pattern = #"^(https|wss)://(\*\.)?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*(:[0-9]{1,5})?$"#
        guard value.count <= 253, value.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return value.lowercased()
    }

    var header: String {
        func sources(_ base: [String], _ declared: [String], none: Bool = false) -> String {
            let all = base + declared
            return all.isEmpty && none ? "'none'" : all.joined(separator: " ")
        }
        return [
            "default-src 'none'",
            "script-src " + sources(["'self'", "'unsafe-inline'"], resourceDomains),
            "style-src " + sources(["'self'", "'unsafe-inline'"], resourceDomains),
            "img-src " + sources(["'self'", "data:", "blob:"], resourceDomains),
            "font-src " + sources(["'self'", "data:"], resourceDomains),
            "media-src " + sources(["'self'", "data:", "blob:"], resourceDomains),
            "connect-src " + sources([], connectDomains, none: true),
            "frame-src " + sources([], frameDomains, none: true),
            "object-src 'none'",
            "base-uri " + (baseURIDomains.isEmpty ? "'self'" : baseURIDomains.joined(separator: " ")),
            "form-action 'none'"
        ].joined(separator: "; ")
    }
}

struct MCPAppView: Equatable, Sendable {
    static let mimeType = "text/html;profile=mcp-app"
    static let maximumLength = 5 * 1024 * 1024

    let uri: String
    let html: String
    let csp: MCPAppCSP
    let prefersBorder: Bool?

    enum Problem: Error, Equatable {
        case missing
        case notHTML(String)
        case tooLarge
    }

    static func read(_ result: ToolJSON, uri: String) throws -> MCPAppView {
        let contents = result["contents"]?.arrayValue ?? []
        guard let item = contents.first(where: { $0["uri"]?.stringValue == uri }) ?? contents.first else {
            throw Problem.missing
        }
        let type = item["mimeType"]?.stringValue ?? ""
        guard type.lowercased().replacingOccurrences(of: " ", with: "").hasPrefix("text/html") else {
            throw Problem.notHTML(type)
        }
        let html: String
        if let text = item["text"]?.stringValue {
            html = text
        } else if let blob = item["blob"]?.stringValue, let data = Data(base64Encoded: blob) {
            guard data.count <= maximumLength else { throw Problem.tooLarge }
            html = String(decoding: data, as: UTF8.self)
        } else {
            throw Problem.missing
        }
        guard html.utf8.count <= maximumLength else { throw Problem.tooLarge }
        guard !html.isEmpty else { throw Problem.missing }
        let ui = item["_meta"]?["ui"]
        let border: Bool? = if case .bool(let value)? = ui?["prefersBorder"] { value } else { nil }
        return MCPAppView(uri: uri, html: html, csp: MCPAppCSP(ui?["csp"]), prefersBorder: border)
    }
}

struct ConversationConnectorView: Equatable, Sendable {
    var tool: String
    var uri: String
    var arguments: ToolJSON?
    var harnessResult: ToolJSON
    var readOnly: Bool

    static func of(tool name: String, label: ConnectorToolLabels.Label, arguments: ToolJSON?,
                   harnessResult: ToolJSON) -> ConversationConnectorView? {
        guard let uri = label.view else { return nil }
        return ConversationConnectorView(tool: name, uri: uri, arguments: arguments, harnessResult: harnessResult,
                                         readOnly: label.readOnly)
    }

    static func textResult(_ text: String?) -> ToolJSON {
        .object(["content": .array([.object(["type": .string("text"), "text": .string(text ?? "")])])])
    }
}

@MainActor
final class ConnectorAppCalls {
    struct Entry: Equatable {
        let connector: UUID
        let task: UUID
        let tool: String
        let arguments: String
        let result: ToolJSON
    }

    static let perTask = 20
    static let total = 200

    private(set) var entries: [Entry] = []

    func forget(connector: UUID) {
        entries.removeAll { $0.connector == connector }
    }

    func forget(task: UUID) {
        entries.removeAll { $0.task == task }
    }

    func record(_ result: ToolJSON, connector: UUID, task: UUID, tool: String, arguments: ToolJSON?) {
        entries.append(Entry(connector: connector, task: task, tool: tool, arguments: MCPAppArguments.key(arguments), result: result))
        if entries.filter({ $0.task == task }).count > Self.perTask,
           let oldest = entries.firstIndex(where: { $0.task == task }) {
            entries.remove(at: oldest)
        }
        if entries.count > Self.total { entries.removeFirst(entries.count - Self.total) }
    }

    func result(task: UUID, tool: String, arguments: ToolJSON?) -> ToolJSON? {
        let key = arguments.map(MCPAppArguments.key)
        return entries.last { $0.task == task && $0.tool == tool && (key == nil || $0.arguments == key) }?.result
    }
}

extension AgentToolResult {
    var callToolResult: ToolJSON {
        var fields: [String: ToolJSON] = [
            "content": .array(content.map { item in
                switch item {
                case .text(let text): .object(["type": .string("text"), "text": .string(text)])
                case .json(let json): json
                case .image(let data, let mimeType):
                    .object(["type": .string("image"), "data": .string(data), "mimeType": .string(mimeType)])
                }
            })
        ]
        if isError { fields["isError"] = .bool(true) }
        if let structuredContent { fields["structuredContent"] = structuredContent }
        return .object(fields)
    }
}
