import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum ImportListParts {
    static func text(_ words: String) -> TextBlock {
        let block = TextBlock()
        WholeWords.show(words, in: block)
        block.textWrapping = .wrap
        return block
    }

    static func introduction(_ words: String) -> TextBlock {
        let block = text(words)
        block.fontSize = 12
        block.foreground = WindowsTheme.secondaryText.brush
        return block
    }

    static func detail(_ words: String) -> TextBlock {
        let block = introduction(words)
        block.fontSize = 12
        return block
    }

    static func warning(_ words: String) -> TextBlock {
        let block = detail(words)
        block.foreground = ComposerParts.orange.brush
        return block
    }

    static func empty(_ words: String) -> TextBlock {
        let block = detail(words)
        block.margin = Thickness(left: 12, top: 24, right: 12, bottom: 24)
        block.horizontalAlignment = .center
        return block
    }

    static func loading() -> ProgressRing {
        let ring = ConversationStyle.spinner(size: 20)
        ring.margin = Thickness(left: 0, top: 24, right: 0, bottom: 24)
        ring.horizontalAlignment = .center
        try? AutomationProperties.setName(ring, L10n.string("Loading…"))
        return ring
    }

    static func heading(_ name: String) -> TextBlock {
        let block = detail(name)
        block.fontWeight = UWP.FontWeight(weight: 600)
        block.margin = Thickness(left: 12, top: 10, right: 12, bottom: 2)
        try? AutomationProperties.setHeadingLevel(block, .level2)
        return block
    }

    static func place(_ list: StackPanel, in scroller: ScrollViewer, named name: String, height: Double = 360,
                      search: TextBox? = nil) {
        list.spacing = 2
        list.margin = Thickness(left: 4, top: 4, right: 14, bottom: 4)
        scroller.height = height
        scroller.content = list
        ListKeys.move(in: list, from: search)
        scroller.background = WindowsTheme.subtleFill.brush
        scroller.cornerRadius = ConversationStyle.corners(8)
        try? AutomationProperties.setName(scroller, name)
    }

    static func row(title: String, detail: String, notes: [TextBlock], harness: HarnessKind, box: CheckBox,
                    trailing: FrameworkElement? = nil) -> Grid {
        let words = StackPanel()
        words.spacing = 2
        words.children.append(ComposerParts.label(title, size: 13, color: WindowsTheme.text, weight: 500))
        words.children.append(ComposerParts.label(detail, size: 11, color: WindowsTheme.secondaryText))
        for note in notes { words.children.append(note) }
        try? ToolTipService.setToolTip(words, title)
        box.minWidth = 0
        box.margin = Thickness(left: 0, top: -7, right: 0, bottom: -7)
        let row = Grid()
        row.columnSpacing = 10
        row.padding = Thickness(left: 12, top: 7, right: 12, bottom: 7)
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let parts: [FrameworkElement?] = [box, HarnessIcon.element(for: harness, size: 16), words, trailing]
        for (column, part) in parts.enumerated() {
            guard let part else { continue }
            part.verticalAlignment = column == 3 ? .center : .top
            try? Grid.setColumn(part, Int32(column))
            row.children.append(part)
        }
        return row
    }
}
