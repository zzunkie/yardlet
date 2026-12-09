import Foundation
import YardletAgentTools

struct ConversationWidget: Equatable, Sendable {
    var title: String
    var code: String

    static func of(_ activity: HarnessActivity) -> ConversationWidget? {
        var input = ConversationAgentRunProjection.arguments(in: activity.input)
        var lazilyCalled = false
        if activity.input?.contains("\"ServerName\"") == true,
           let call = AgentToolHarnessApproval.antigravityLazyCall(kind: activity.kind, title: activity.title,
                                                                   input: input) {
            guard call.tool == WidgetToolCatalog.showWidget else { return nil }
            input = call.arguments
            lazilyCalled = true
        }
        if let result = activity.output {
            guard result.utf8.prefix(longestAnswer + 1).count <= longestAnswer,
                  result.contains(WidgetToolCatalog.resultSignature) else { return nil }
        } else {
            guard activity.outcome != .failed, lazilyCalled || isYardletShowWidget(activity) else { return nil }
        }
        guard case let .object(arguments)? = input,
              case let .string(code)? = arguments[WidgetToolCatalog.widgetCode],
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              code.utf8.count <= WidgetToolCatalog.maximumCodeLength else { return nil }
        var title = ""
        if case let .string(text)? = arguments[WidgetToolCatalog.title] { title = text }
        return ConversationWidget(
            title: String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(WidgetToolCatalog.maximumTitleLength)),
            code: code)
    }

    private static func isYardletShowWidget(_ activity: HarnessActivity) -> Bool {
        for raw in [activity.kind, activity.title] {
            for token in raw.split(whereSeparator: \.isWhitespace) {
                if isYardletShowWidgetToken(token) { return true }
            }
        }
        return false
    }

    private static func isYardletShowWidgetToken(_ raw: Substring) -> Bool {
        let lower = raw.trimmingCharacters(in: CharacterSet(charactersIn: "`\"'()[]")).lowercased()
        guard lower.hasSuffix("show_widget"), lower.count > "show_widget".count else { return false }
        let beforeTool = lower.dropLast("show_widget".count)
        guard let separator = beforeTool.last, "/:._".contains(separator) else { return false }
        let serverPart = beforeTool.dropLast().trimmingCharacters(in: CharacterSet(charactersIn: "/:._"))
        let strippedMCP: Substring
        if serverPart.hasPrefix("mcp") {
            let afterMCP = serverPart.dropFirst(3)
            guard let first = afterMCP.first, "/:._".contains(first) else { return false }
            strippedMCP = afterMCP.drop(while: { "/:._".contains($0) })
        } else {
            strippedMCP = Substring(serverPart)
        }
        if strippedMCP == "yardlet" { return true }
        if strippedMCP.hasPrefix("yardlet_") {
            let suffix = strippedMCP.dropFirst("yardlet_".count)
            return !suffix.isEmpty && suffix.allSatisfy(\.isHexDigit)
        }
        return false
    }

    static let longestAnswer = 4 * WidgetToolCatalog.longestResult
}
