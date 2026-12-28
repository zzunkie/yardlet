import Foundation
import UWP
import WinUI

@MainActor
enum MarkdownReviewPage {
    private static let blocksAtOnce = 60

    static func view(_ rows: [MarkdownReviewDiff.Row], name: String, links: ConversationLinks) -> ScrollViewer {
        let page = StackPanel()
        page.maxWidth = 760
        page.horizontalAlignment = .left
        page.padding = Thickness(left: 0, top: 8, right: 0, bottom: 24)
        let isUnchanged = !rows.contains { if case .block = $0 { true } else { false } }
        if isUnchanged {
            let words = ConversationStyle.prose(L10n.string("The rendered document has no changed blocks."),
                                                size: ConversationStyle.calloutSize, tone: .secondary)
            words.margin = Thickness(left: 14, top: 10, right: 14, bottom: 10)
            page.children.append(words)
        }
        let shown = StackPanel()
        page.children.append(shown)
        FilePreviews.extend(page, by: blocksAtOnce, of: rows.count) { index in
            switch rows[index] {
            case let .block(block): shown.children.append(element(block, links: links))
            case let .unchanged(_, blocks): shown.children.append(folded(blocks, links: links))
            }
        }
        return FilePreviews.scroller(page, name: name, sideways: false)
    }

    private static func element(_ block: MarkdownReviewDiff.Block, links: ConversationLinks) -> UIElement {
        let words = words(of: block.source, links: links)
        words.margin = Thickness(left: 14, top: 6, right: 12, bottom: 6)
        let place = Grid()
        place.children.append(words)
        guard let tint = tint(of: block.change) else { return place }
        if block.change == .removed { words.opacity = 0.6 }
        place.background = tint.opacity(DiffLinesView.lineTint).brush
        let bar = Border()
        bar.width = 3
        bar.horizontalAlignment = .left
        bar.background = tint.solid.brush
        place.children.append(bar)
        try? AutomationProperties.setName(place, L10n.string(block.change == .added ? "Added" : "Deleted"))
        return place
    }

    private static func words(of source: String, links: ConversationLinks) -> FrameworkElement {
        let entries = WorkspaceMarkdownFile(source)?.entries ?? []
        guard entries.count == 1, case .table = entries[0], let table = MarkdownView.pageElement(entries[0], links: links)
        else { return MarkdownView.element(source, links: links) }
        return table
    }

    private static func tint(of change: MarkdownReviewDiff.Change) -> Tint? {
        switch change {
        case .added: ConversationStyle.green
        case .removed: ConversationStyle.red
        case .unchanged: nil
        }
    }

    private static func folded(_ blocks: [MarkdownReviewDiff.Block], links: ConversationLinks) -> UIElement {
        let place = StackPanel()
        let title = L10n.format("%d unchanged blocks", blocks.count)
        let words = ConversationStyle.row([
            ConversationStyle.icon("\u{E712}", size: 11),
            ConversationStyle.text(title, size: ConversationStyle.captionSize, tone: .secondary, selectable: false, wraps: false),
        ], spacing: 6)
        let button = Button()
        ComposerParts.styleFlat(button, rest: WindowsTheme.subtleFill.brush, radius: 0)
        button.content = words
        button.padding = Thickness(left: 14, top: 6, right: 14, bottom: 6)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .left
        try? AutomationProperties.setName(button, title)
        try? ToolTipService.setToolTip(button, L10n.string("Show unchanged blocks"))
        let opened = StackPanel()
        button.click.addHandler { sender, _ in
            let shown = StackPanel()
            opened.children.append(shown)
            FilePreviews.extend(opened, by: blocksAtOnce, of: blocks.count) { shown.children.append(element(blocks[$0], links: links)) }
            (sender as? Button)?.visibility = .collapsed
        }
        place.children.append(button)
        place.children.append(opened)
        return place
    }
}
