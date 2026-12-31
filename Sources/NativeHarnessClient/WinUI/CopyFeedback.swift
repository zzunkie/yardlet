import UWP
import WinUI

@MainActor
final class CopyFeedback {
    private let title: String
    private let mark: FontIcon
    private let glyph: String
    private let words: TextBlock?
    private var shown = 0

    init(_ title: String, mark: FontIcon, words: TextBlock? = nil) {
        self.title = title
        self.mark = mark
        self.words = words
        glyph = mark.glyph
    }

    func show(_ copied: Bool, on button: Button?) {
        let note = L10n.string(copied ? "Copied" : "Copy failed")
        mark.glyph = copied ? ConversationStyle.Glyph.check : glyph
        words?.text = note
        let showsTip = words?.visibility != .visible
        if let button {
            try? AutomationProperties.setItemStatus(button, note)
            if showsTip { try? ToolTipService.setToolTip(button, note) }
        }
        shown += 1
        let current = shown
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard current == shown else { return }
            mark.glyph = glyph
            words?.text = title
            guard let button else { return }
            try? AutomationProperties.setItemStatus(button, "")
            if showsTip { try? ToolTipService.setToolTip(button, title) }
        }
    }
}

@MainActor
enum DialogCopy {
    static func tell(_ isCopied: Bool, on dialog: ContentDialog?, titled title: String) {
        guard let dialog else { return }
        if !isCopied { WindowsBeep.refuse() }
        dialog.primaryButtonText = L10n.string(isCopied ? "Copied" : "Copy failed")
        Task {
            try? await Task.sleep(for: .seconds(2))
            dialog.primaryButtonText = title
        }
    }
}

@MainActor
struct HoverCopy {
    let title: String
    var glyph = ConversationStyle.Glyph.copy
    let payload: @MainActor () -> String?

    private static let buttonSize: Double = 22

    static func over(_ content: FrameworkElement, _ copies: [HoverCopy], top: Double = 3) -> Grid {
        over(content, buttons: copies.map { $0.button() }, top: top)
    }

    static func over(_ content: FrameworkElement, buttons: [UIElement], top: Double = 3) -> Grid {
        let area = Grid()
        area.background = ConversationStyle.clear.brush
        area.children.append(content)
        let row = ConversationStyle.row(buttons, spacing: 2)
        row.margin = Thickness(left: 3, top: top, right: 3, bottom: -top - buttonSize)
        row.horizontalAlignment = .right
        row.verticalAlignment = .top
        area.children.append(row)
        ConversationStyle.revealOnHover(row, in: area)
        return area
    }

    func button() -> Border {
        let mark = ConversationStyle.icon(glyph, size: 11)
        mark.horizontalAlignment = .center
        let frame = Border()
        frame.background = WindowsTheme.elevated.brush
        frame.cornerRadius = ConversationStyle.corners(5)
        frame.child = ConversationWorkLines.copyButton(mark, title: title, payload: payload)
        return frame
    }
}
