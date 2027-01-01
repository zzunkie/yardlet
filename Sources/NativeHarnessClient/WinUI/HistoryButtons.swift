import Foundation
import UWP
import WinUI

@MainActor
final class HistoryButtons {
    struct State: Equatable {
        var canGoBack = false
        var canGoForward = false
    }

    let view = StackPanel()
    var goBack: @MainActor () -> Void = {}
    var goForward: @MainActor () -> Void = {}
    var isCovered: @MainActor () -> Bool = { false }
    var onLeave: @MainActor () -> Void = {}
    private let back: Button
    private let forward: Button
    private let tools: [DesignTool]
    private let group: DesignPanel?
    private var state: State?

    init() {
        let look = TitleBarLook.shown, backGlyph = "\u{E72B}", forwardGlyph = "\u{E72A}"
        if look.isDesign {
            let first = DesignTool(.grouped, backGlyph, name: L10n.string("Back")) {}
            let second = DesignTool(.grouped, forwardGlyph, name: L10n.string("Forward")) {}
            tools = [first, second]
            group = DesignTool.group(tools)
            back = first.button
            forward = second.button
        } else {
            tools = []
            group = nil
            back = Self.button(backGlyph, L10n.string("Back"))
            forward = Self.button(forwardGlyph, L10n.string("Forward"))
        }
        view.orientation = .horizontal
        view.spacing = 2
        view.verticalAlignment = .center
        view.margin = Thickness(left: look.historyLead, top: 0, right: 0, bottom: 0)
        back.click.addHandler { [weak self] _, _ in self?.goBack() }
        forward.click.addHandler { [weak self] _, _ in self?.goForward() }
        if let group {
            view.children.append(group.view)
        } else {
            view.children.append(back)
            view.children.append(forward)
        }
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

    var interactive: [FrameworkElement] {
        let enabled = [back, forward].filter(\.isEnabled)
        guard let group, !enabled.isEmpty else { return enabled }
        return [group.view]
    }

    func show(_ next: State) {
        guard next != state else { return }
        state = next
        enable(back, next.canGoBack)
        enable(forward, next.canGoForward)
    }

    private func enable(_ button: Button, _ enabled: Bool) {
        if !enabled, button.focusState != .unfocused { onLeave() }
        button.isEnabled = enabled
        guard group == nil else { return }
        (button.content as? FontIcon)?.foreground = (enabled ? WindowsTheme.secondaryText : WindowsTheme.tertiaryText).brush
    }

    private static func button(_ glyph: String, _ title: String) -> Button {
        ComposerParts.iconButton(glyph, name: title, size: 12, foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    }
}
