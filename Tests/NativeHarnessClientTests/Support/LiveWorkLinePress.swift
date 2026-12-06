import AppKit
@testable import NativeHarnessClient

extension NSView {
    @discardableResult
    func openLiveWorkLine(step: String? = nil) -> Bool {
        let steps = [L10n.string("1 step"), L10n.format("%lld steps", Int64(2)).replacingOccurrences(of: "2", with: "")]
        func isLiveLine(_ label: String) -> Bool {
            if let step { return label.hasPrefix(step + ", ") }
            return steps.contains { !$0.isEmpty && label.contains($0) }
        }
        return pressFirstButton { label, value in isLiveLine(label) && value == L10n.string("Collapsed") }
    }

    func pressTurnHeader() -> Bool {
        pressButton { label in
            ConversationDrawing.isWorkTime(label) || label.hasPrefix(L10n.string("Work details"))
                || label.contains(L10n.format("Working for %lld seconds", Int64(0)).prefix(4))
        }
    }

    @discardableResult
    func pressButton(labeled label: String) -> Bool {
        pressFirstButton { found, _ in found == label }
    }

    @discardableResult
    func pressButton(where matches: (String) -> Bool) -> Bool {
        pressFirstButton { label, _ in matches(label) }
    }

    private func pressFirstButton(where matches: (String, String?) -> Bool) -> Bool {
        WindowlessRender.withAccessibilityTree {
            func visit(_ node: AnyObject) -> AnyObject? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    let value: Any? = (child.accessibilityValue?() as Any??) ?? nil
                    if let label = child.accessibilityLabel?() ?? nil, matches(label, value as? String),
                       (child.accessibilityRole?() ?? nil) == NSAccessibility.Role.button { return child }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            return visit(self)?.accessibilityPerformPress?() ?? false
        }
    }
}
