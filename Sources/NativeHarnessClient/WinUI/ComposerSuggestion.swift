import UWP
import WinUI

struct ComposerPrompt: Equatable {
    var placeholder: String
    var suggestion: String?
    var hint = ""

    var words: String { suggestion ?? placeholder }

    static func hint(taking suggestion: String, table: WindowsShortcutTable) -> String {
        guard let key = table.displayText(for: .complete) ?? table.displayText(for: .acceptSuggestion) else {
            return L10n.format("Suggested message: %@", suggestion)
        }
        return L10n.format("Press %1$@ to use the suggested message: %2$@", key, suggestion)
    }
}

enum ComposerSuggestionKey {
    static func takes(_ chord: WindowsKeyChord, text: @autoclosure () -> String, isHeld: Bool, isComposing: Bool,
                      table: WindowsShortcutTable = .standard) -> Bool {
        guard !isHeld, !isComposing,
              table.commands(for: chord, in: .composer).contains(where: { $0 == .complete || $0 == .acceptSuggestion })
        else { return false }
        return text().isEmpty
    }
}

extension ComposerCard {
    static let suggestionLines: Int32 = 2

    func show(_ next: ComposerPrompt) {
        guard next != prompt else { return }
        let isNew = next.suggestion != nil && next.suggestion != prompt?.suggestion
        prompt = next
        field.placeholderText = next.words
        guard let suggestion = next.suggestion else {
            try? field.clearValue(AutomationProperties.nameProperty)
            ComposerKeys.tell(field, next.hint)
            return
        }
        cutSuggestion()
        let hint = ComposerPrompt.hint(taking: suggestion, table: WindowsShortcutPreferences.shared.table)
        try? AutomationProperties.setName(field, next.placeholder)
        try? AutomationProperties.getDescribedBy(field)?.clear()
        ComposerKeys.tell(field, hint)
        if isNew, field.focusState != .unfocused { ScreenReader.say(hint, from: field) }
    }

    func cutSuggestion() {
        guard prompt?.suggestion != nil else { return }
        _ = try? field.applyTemplate()
        guard let block = Self.placeholderBlock(in: field), block.maxLines != Self.suggestionLines else { return }
        block.maxLines = Self.suggestionLines
        block.textTrimming = .characterEllipsis
    }

    private static func placeholderBlock(in element: DependencyObject) -> TextBlock? {
        guard let count = try? VisualTreeHelper.getChildrenCount(element) else { return nil }
        for index in 0..<max(count, 0) {
            guard let child = try? VisualTreeHelper.getChild(element, index) else { continue }
            if let block = child as? TextBlock {
                if block.name == "PlaceholderTextContentPresenter" { return block }
            } else if let found = placeholderBlock(in: child) {
                return found
            }
        }
        return nil
    }
}
