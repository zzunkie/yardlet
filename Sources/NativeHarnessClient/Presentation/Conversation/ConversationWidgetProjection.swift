import Foundation
import YardletAgentTools

struct ConversationWidget: Equatable, Sendable {
    var title: String
    var code: String

    static func of(_ activity: HarnessActivity) -> ConversationWidget? {
        if let result = activity.output {
            guard result.utf8.prefix(longestAnswer + 1).count <= longestAnswer,
                  holds(result, WidgetToolCatalog.resultSignature) else { return nil }
        } else if activity.outcome == .failed {
            return nil
        }
        let mayBeLazy = AgentToolHarnessApproval.mayBeAntigravityLazyCall(kind: activity.kind)
            && activity.input.map { holds($0, #""ServerName""#) } == true
        let isNamed = activity.output == nil && isYardletShowWidget(activity)
        guard mayBeLazy || activity.output != nil || isNamed else { return nil }
        var input = ConversationAgentRunProjection.arguments(in: activity.input)
        var lazilyCalled = false
        if mayBeLazy,
           let call = AgentToolHarnessApproval.antigravityLazyCall(kind: activity.kind, title: activity.title,
                                                                   input: input) {
            guard call.tool == WidgetToolCatalog.showWidget else { return nil }
            input = call.arguments
            lazilyCalled = true
        }
        if activity.output == nil {
            guard lazilyCalled || isNamed else { return nil }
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

    private static func holds(_ text: String, _ part: String) -> Bool {
        var text = text, part = part
        return part.withUTF8 { part in
            text.withUTF8 { text in
                guard let first = part.first, part.count <= text.count else { return part.isEmpty }
                var start = 0
                while start <= text.count - part.count {
                    if text[start] == first {
                        var offset = 1
                        while offset < part.count, text[start + offset] == part[offset] { offset += 1 }
                        if offset == part.count { return true }
                    }
                    start += 1
                }
                return false
            }
        }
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
