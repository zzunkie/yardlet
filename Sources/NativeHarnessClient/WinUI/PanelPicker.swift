import Foundation
import UWP
import WinUI

@MainActor
final class PanelPicker {
    struct Choice {
        let title: String
        let isOn: Bool
        let pick: @MainActor () -> Void
    }

    let button = Button()
    private let name: String
    private let words = ComposerParts.label("", size: 12, color: WindowsTheme.text, weight: 400)
    private let menu = MenuFlyout()
    private let choices: @MainActor () -> [Choice]

    init(_ name: String, limit: Double = 160, choices: @escaping @MainActor () -> [Choice]) {
        self.name = name
        self.choices = choices
        ComposerParts.styleFlat(button)
        button.height = ComposerParts.controlHeight
        button.padding = Thickness(left: 7, top: 0, right: 7, bottom: 0)
        button.verticalAlignment = .center
        words.maxWidth = limit
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 5
        row.children.append(words)
        row.children.append(ConversationStyle.icon("\u{E70D}", size: 8))
        button.content = row
        menu.placement = .bottomEdgeAlignedLeft
        menu.opening.addHandler { [weak self] _, _ in self?.fill() }
        button.flyout = menu
    }

    func show(_ title: String?, help: String? = nil) {
        button.visibility = title == nil ? .collapsed : .visible
        guard let title else { return }
        words.text = title
        try? AutomationProperties.setName(button, "\(name), \(title)")
        try? ToolTipService.setToolTip(button, help ?? name)
        if menu.items.size == 0 { fill() }
    }

    private func fill() {
        menu.items.clear()
        for choice in choices() {
            let item = ToggleMenuFlyoutItem()
            item.text = choice.title
            item.isChecked = choice.isOn
            item.click.addHandler { _, _ in choice.pick() }
            menu.items.append(item)
        }
    }
}
