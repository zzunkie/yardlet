import Foundation
import UWP
import WinUI

@MainActor
enum PanelBand {
    typealias Action = (title: String, run: @MainActor () -> Void)

    private nonisolated static let leastWords = 150.0
    private nonisolated static let side = 10.0
    private nonisolated static let gap = 10.0

    nonisolated static func standsBelow(words: Double, buttons: Double, width: Double) -> Bool {
        width - 2 * side - gap - buttons < min(words, max(leastWords, words * 0.6))
    }

    static func make(_ text: String, glyph: String? = nil, size: Double = ConversationStyle.captionSize,
                     actions: [Action] = []) -> Grid {
        let band = Grid()
        band.background = WindowsTheme.subtleFill.brush
        band.padding = Thickness(left: side, top: 7, right: side, bottom: 7)
        band.columnSpacing = gap
        SidebarStyle.columns(band, [SidebarStyle.star, SidebarStyle.auto])
        for _ in 0..<2 {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            band.rowDefinitions.append(row)
        }
        let words = ConversationStyle.prose(text, size: size, tone: .secondary)
        words.verticalAlignment = .center
        if let glyph {
            let mark = ConversationStyle.icon(glyph, size: size + 1)
            let marked = ConversationStyle.marked(mark, words, spacing: 6)
            mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
            band.children.append(marked)
        } else {
            band.children.append(words)
        }
        if !actions.isEmpty, let said = band.children.getAt(0) {
            place(actions, beside: band, words: HomeRows.width(said))
        }
        return band
    }

    private static func place(_ actions: [Action], beside band: Grid, words: Double) {
        let buttons = ConversationStyle.row(actions.map { action in
            let label = ConversationStyle.text(action.title, size: ConversationStyle.captionSize, selectable: false, wraps: false)
            label.foreground = WindowsTheme.accentText.brush
            return ConversationStyle.plainButton(label, name: action.title, action: action.run)
        }, spacing: 10)
        buttons.verticalAlignment = .center
        try? Grid.setColumn(buttons, 1)
        band.children.append(buttons)
        band.sizeChanged.addHandler { _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            let isBelow = standsBelow(words: words, buttons: Double(buttons.desiredSize.width),
                                      width: Double(change.newSize.width))
            buttons.margin = Thickness(left: 0, top: isBelow ? 4 : 0, right: 0, bottom: 0)
            try? Grid.setRow(buttons, isBelow ? 1 : 0)
            try? Grid.setColumn(buttons, isBelow ? 0 : 1)
            try? Grid.setColumnSpan(buttons, isBelow ? 2 : 1)
        }
    }
}
