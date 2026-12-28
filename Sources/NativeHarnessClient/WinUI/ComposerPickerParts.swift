import UWP
import WinUI

@MainActor
enum ComposerPickerParts {
    static let rowHeight: Double = 32
    static let rowOutset: Double = 10
    static let sectionOutset: Double = 2

    static func row(_ content: UIElement, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, radius: 7)
        SidebarStyle.least(rowHeight, of: button)
        button.content = content
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        button.margin = Thickness(left: -rowOutset, top: 0, right: -rowOutset, bottom: 0)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func line() -> Border {
        let line = Border()
        line.height = 1
        line.background = WindowsTheme.separator.brush
        line.margin = Thickness(left: -rowOutset, top: 5, right: -rowOutset, bottom: 5)
        return line
    }

    static func sides(_ side: Double, top: Double = 0, bottom: Double = 0) -> Thickness {
        Thickness(left: side, top: top, right: side, bottom: bottom)
    }

    static func heading(_ words: String) -> TextBlock {
        ComposerParts.label(words, size: ConversationStyle.captionSize, weight: 600)
    }

    static func describe(_ button: Button, _ choice: ProviderCapabilityChoice) {
        try? AutomationProperties.setName(button, choice.name)
        guard let description = choice.description, !description.isEmpty else { return }
        try? ToolTipService.setToolTip(button, description)
        try? AutomationProperties.setHelpText(button, description)
    }

    static func say(isSelected: Bool, of button: Button) {
        try? AutomationProperties.setItemStatus(button, isSelected ? L10n.string("Selected") : "")
    }

    static func hasFocus(_ control: WinUI.Control) -> Bool { control.focusState != .unfocused }
}

@MainActor
final class ComposerPickerRow {
    let button: Button
    private let check = ComposerParts.glyph(ConversationStyle.Glyph.check, size: 10, color: WindowsTheme.accent)
    private let number: TextBlock?

    init(_ choice: ProviderCapabilityChoice, number: Int? = nil, action: @escaping @MainActor () -> Void) {
        let content = Grid()
        content.columnSpacing = 8
        SidebarStyle.columns(content, [SidebarStyle.star, SidebarStyle.auto])
        content.children.append(ComposerParts.label(choice.name, color: WindowsTheme.text, weight: 400))
        self.number = number.map {
            ComposerParts.label("\($0)", size: ConversationStyle.captionSize, color: WindowsTheme.tertiaryText, weight: 400)
        }
        for mark in [check, self.number].compactMap({ $0 as FrameworkElement? }) {
            try? Grid.setColumn(mark, 1)
            content.children.append(mark)
        }
        button = ComposerPickerParts.row(content, action: action)
        ComposerPickerParts.describe(button, choice)
    }

    func show(isSelected: Bool, isEnabled: Bool) {
        check.visibility = isSelected ? .visible : .collapsed
        number?.visibility = isSelected ? .collapsed : .visible
        button.isEnabled = isEnabled
        button.opacity = isEnabled ? 1 : 0.5
        ComposerPickerParts.say(isSelected: isSelected, of: button)
    }
}

@MainActor
final class ComposerPickerCapsule {
    let button = Button()
    private let frame = Border()
    private let label: TextBlock

    init(_ choice: ProviderCapabilityChoice, height: Double, action: @escaping @MainActor () -> Void) {
        let height = TextScale.shared.value.height(height, holding: ConversationStyle.captionSize)
        label = ComposerParts.label(choice.name, size: ConversationStyle.captionSize)
        label.horizontalAlignment = .center
        frame.child = label
        frame.height = height
        frame.padding = Thickness(left: 5, top: 0, right: 5, bottom: 0)
        frame.cornerRadius = ComposerParts.corners(height / 2)
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        ComposerParts.styleFlat(button, radius: height / 2)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.verticalAlignment = .center
        button.content = frame
        button.click.addHandler { _, _ in action() }
        ComposerPickerParts.describe(button, choice)
    }

    func show(isSelected: Bool, isEnabled: Bool) {
        label.foreground = (isSelected ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        frame.background = isSelected ? WindowsTheme.selectedFill.brush : ComposerParts.clear
        frame.borderBrush = isSelected ? ComposerParts.clear : WindowsTheme.strongSeparator.brush
        button.isEnabled = isEnabled
        ComposerPickerParts.say(isSelected: isSelected, of: button)
    }
}
