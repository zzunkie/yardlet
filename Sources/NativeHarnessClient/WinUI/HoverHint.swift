import Foundation
import WinUI

@MainActor
enum HoverHint {
    nonisolated static let longestSpoken = 200

    static func show(_ hint: String?, on element: FrameworkElement, over area: FrameworkElement? = nil, after first: String? = nil) {
        try? ToolTipService.setToolTip(area ?? element, hint)
        let known = [try? AutomationProperties.getName(element), try? AutomationProperties.getItemStatus(element)]
        let words = spoken([first, hint].compactMap(\.self).joined(separator: "\n"), beyond: known.compactMap(\.self))
        guard words != (try? AutomationProperties.getHelpText(element)) ?? "" else { return }
        try? AutomationProperties.setHelpText(element, words)
    }

    nonisolated static func spoken(_ hint: String, beyond known: [String]) -> String {
        let lines = hint.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in !line.isEmpty && !known.contains { says($0, line) } }
        let whole = lines.joined(separator: ", ")
        guard whole.count > longestSpoken else { return whole }
        return lines.first.flatMap { $0.count > longestSpoken ? nil : $0 } ?? ""
    }

    nonisolated private static func says(_ known: String, _ line: String) -> Bool {
        var rest = known[...]
        while let place = rest.range(of: line) {
            let before = known[..<place.lowerBound], after = known[place.upperBound...]
            let starts = before.isEmpty || before.hasSuffix(", ") || before.hasSuffix(": ")
            let ends = after.isEmpty || after.hasPrefix(", ") || after.hasPrefix(": ")
            if starts, ends { return true }
            rest = known[place.upperBound...]
        }
        return false
    }
}
