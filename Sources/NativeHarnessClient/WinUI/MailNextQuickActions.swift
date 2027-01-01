import Foundation
import WinUI

@MainActor
final class MailNextQuickActions {
    private let line = StackPanel()
    private let panel: DesignPanel
    private let act: @MainActor (MailThreadKey, MailThreadChange) -> Void
    private var drawn: [WindowsMailQuickAction] = []
    private var host: (key: MailThreadKey, row: MailNextThreadRow)?

    init(act: @escaping @MainActor (MailThreadKey, MailThreadChange) -> Void) {
        self.act = act
        line.orientation = .horizontal
        panel = DesignPanel(.control, line)
        panel.padding = DesignParts.sides(3)
        panel.view.horizontalAlignment = .right
        panel.view.verticalAlignment = .top
        panel.view.margin = DesignParts.sides(0, 4, 6 - SidebarStyle.rowTrailingPadding, 0)
        try? AutomationProperties.setAccessibilityView(panel.view, .raw)
    }

    var key: MailThreadKey? { host?.key }

    func show(_ actions: [WindowsMailQuickAction], on row: MailNextThreadRow, of key: MailThreadKey) {
        guard !actions.isEmpty else { return hide() }
        if host?.row !== row {
            hide()
            row.take(panel.view)
        }
        host = (key, row)
        guard actions != drawn else { return }
        drawn = actions
        line.children.clear()
        for action in actions { line.children.append(button(action)) }
    }

    func hide() {
        host?.row.giveBack()
        host = nil
    }

    private func button(_ action: WindowsMailQuickAction) -> Button {
        let glyph = switch action {
        case .archive: MailParts.Glyph.archive
        case .delete: MailParts.Glyph.trash
        case let .star(star): star ? MailParts.Glyph.star : MailParts.Glyph.starred
        }
        let button = DesignParts.iconButton(glyph, name: action.title, side: Double(DesignMailMetrics.chip)) { [weak self] in
            guard let self, let key = self.key else { return }
            if action.change.movesThread { self.hide() }
            self.act(key, action.change)
        }
        button.isTabStop = false
        return button
    }
}
