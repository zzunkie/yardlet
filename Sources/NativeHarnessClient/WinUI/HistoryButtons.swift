import Foundation
import UWP
import WinUI

@MainActor
final class HistoryButtons {
    struct State: Equatable {
        var canGoBack = false
        var canGoForward = false
    }

    static let width: Double = 66

    let view = StackPanel()
    var goBack: @MainActor () -> Void = {}
    var goForward: @MainActor () -> Void = {}
    var isCovered: @MainActor () -> Bool = { false }
    var onLeave: @MainActor () -> Void = {}
    private let back = HistoryButtons.button("\u{E72B}", L10n.string("Back"))
    private let forward = HistoryButtons.button("\u{E72A}", L10n.string("Forward"))
    private var state: State?

    init() {
        view.orientation = .horizontal
        view.spacing = 2
        view.verticalAlignment = .center
        view.margin = Thickness(left: 8, top: 0, right: 0, bottom: 0)
        back.click.addHandler { [weak self] _, _ in self?.goBack() }
        forward.click.addHandler { [weak self] _, _ in self?.goForward() }
        view.children.append(back)
        view.children.append(forward)
        show(State())
        WindowsShortcutPreferences.follow { [weak self] in
            guard let self else { return false }
            try? ToolTipService.setToolTip(self.back, WindowsShortcut.back.named(L10n.string("Back")))
            try? ToolTipService.setToolTip(self.forward, WindowsShortcut.forward.named(L10n.string("Forward")))
            return true
        }
    }

    func takeMouseButtons(on root: UIElement) {
        root.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let buttons = try? args.getCurrentPoint(sender as? UIElement)?.properties,
                  buttons.isXButton1Pressed || buttons.isXButton2Pressed else { return }
            args.handled = true
            guard !self.isCovered() else { return }
            if buttons.isXButton1Pressed { self.goBack() } else { self.goForward() }
        }
    }

    var interactive: [FrameworkElement] { [back, forward].filter(\.isEnabled) }

    func show(_ next: State) {
        guard next != state else { return }
        state = next
        enable(back, next.canGoBack)
        enable(forward, next.canGoForward)
    }

    private func enable(_ button: Button, _ enabled: Bool) {
        if !enabled, button.focusState != .unfocused { onLeave() }
        button.isEnabled = enabled
        (button.content as? FontIcon)?.foreground = (enabled ? WindowsTheme.secondaryText : WindowsTheme.tertiaryText).brush
    }

    private static func button(_ glyph: String, _ title: String) -> Button {
        ComposerParts.iconButton(glyph, name: title, size: 12, foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    }
}
