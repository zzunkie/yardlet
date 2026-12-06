import Foundation

package struct AgentToolFailure: Equatable, Sendable {
    package enum Kind: String, Codable, Sendable {
        case invalidArguments = "invalid_arguments"
        case unknownTool = "unknown_tool"
        case notFound = "not_found"
        case archived
        case refused
        case timedOut = "timed_out"
        case outcomeUnknown = "outcome_unknown"
        case unreachable
    }

    package enum Retry: String, Codable, Sendable {
        case no
        case withChanges = "with_changes"
        case later
        case afterChecking = "after_checking"
    }

    package var kind: Kind
    package var retry: Retry
    package var details: [String: ToolJSON]

    package init(_ kind: Kind, retry: Retry, details: [String: ToolJSON] = [:]) {
        self.kind = kind
        self.retry = retry
        self.details = details
    }
}

extension AgentToolResult {
    package static func failure(_ message: String, _ failure: AgentToolFailure) -> AgentToolResult {
        var error = failure.details
        error["kind"] = .string(failure.kind.rawValue)
        error["retry"] = .string(failure.retry.rawValue)
        error["message"] = .string(message)
        return AgentToolResult(content: [.text(message)], isError: true, structuredContent: .object(["error": .object(error)]))
    }

    package static func failure(_ message: String, _ kind: AgentToolFailure.Kind, retry: AgentToolFailure.Retry,
                                details: [String: ToolJSON] = [:]) -> AgentToolResult {
        failure(message, AgentToolFailure(kind, retry: retry, details: details))
    }

    package var failure: AgentToolFailure? {
        guard isError, let error = structuredContent?["error"]?.objectValue,
              let kind = error["kind"]?.stringValue.flatMap(AgentToolFailure.Kind.init(rawValue:)),
              let retry = error["retry"]?.stringValue.flatMap(AgentToolFailure.Retry.init(rawValue:))
        else { return nil }
        return AgentToolFailure(kind, retry: retry,
                                details: error.filter { !["kind", "retry", "message"].contains($0.key) })
    }
}

package enum AgentToolArgumentCheck {
    package static func failure(tool: String, arguments: ToolJSON, schema: ToolJSON) -> AgentToolResult? {
        guard let given = arguments.objectValue else { return nil }
        let properties = schema["properties"]?.objectValue ?? [:]
        let required = (schema["required"]?.arrayValue ?? []).compactMap(\.stringValue)
        let missing = required.filter { given[$0] == nil || given[$0] == .null }
        guard !missing.isEmpty else { return nil }
        let unexpected = given.keys.filter { properties[$0] == nil }.sorted()
        let optional = properties.keys.filter { !required.contains($0) }.sorted()
        var message = "\(tool) was not run: it needs \(AgentToolNames.phrase(missing, "and"))."
        for name in missing {
            let values = properties[name]?["enum"]?.arrayValue?.compactMap(\.stringValue) ?? []
            if !values.isEmpty { message += " \(name) takes one of: \(values.joined(separator: ", "))." }
        }
        if !unexpected.isEmpty { message += " It takes no \(AgentToolNames.phrase(unexpected, "or"))." }
        message += " Its arguments: " + (required.map { "\($0) (required)" } + optional).joined(separator: ", ") + "."
        return .failure(message, .invalidArguments, retry: .withChanges, details: [
            "tool": .string(tool),
            "missing": .array(missing.map(ToolJSON.string)),
            "unexpected": .array(unexpected.map(ToolJSON.string)),
            "required": .array(required.map(ToolJSON.string)),
            "optional": .array(optional.map(ToolJSON.string))
        ])
    }
}

package enum AgentToolNames {
    package static let listedFamilyLimit = 40

    package static func family(of name: String, in names: [String]) -> [String] {
        guard let end = name.firstIndex(of: "_"), end != name.startIndex else { return [] }
        let prefix = name[...end]
        return names.filter { $0.hasPrefix(prefix) && $0 != name }
    }

    package static func listed(_ names: [String]) -> String {
        let shown = names.prefix(listedFamilyLimit).joined(separator: ", ")
        return names.count > listedFamilyLimit ? shown + " and \(names.count - listedFamilyLimit) more" : shown
    }

    static func phrase(_ words: [String], _ conjunction: String) -> String {
        guard words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " \(conjunction) " + words[words.count - 1]
    }
}
