import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class MarkdownReviewPage {
    private static let blocksAtOnce = 60

    let view: ScrollViewer
    private let rows: [MarkdownReviewDiff.Row]
    private let shown = StackPanel()
    private var start: (row: Int, into: Double)?

    init(_ rows: [MarkdownReviewDiff.Row], name: String, links: ConversationLinks, after earlier: MarkdownReviewPage? = nil) {
        self.rows = rows
        if let earlier, let place = earlier.place, let row = Self.index(of: place.row, in: earlier.rows, among: rows) {
            start = (row, place.into)
        }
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
        page.children.append(shown)
        let atOnce = (start?.row ?? 0) + FilePreviews.blocksAtOnce
        FilePreviews.extend(page, by: max(Self.blocksAtOnce, atOnce), atOnce: atOnce, of: rows.count) { [shown] index in
            switch rows[index] {
            case let .block(block): shown.children.append(Self.element(block, links: links))
            case let .unchanged(_, blocks): shown.children.append(Self.folded(blocks, links: links))
            }
        }
        view = FilePreviews.scroller(page, name: name, sideways: false)
    }

    nonisolated static func index(of row: Int, in old: [MarkdownReviewDiff.Row], among next: [MarkdownReviewDiff.Row]) -> Int? {
        guard old.indices.contains(row), !next.isEmpty else { return nil }
        func words(_ row: MarkdownReviewDiff.Row) -> (change: MarkdownReviewDiff.Change?, sources: [String]) {
            switch row {
            case let .block(block): (block.change, [block.source])
            case let .unchanged(_, blocks): (nil, blocks.map(\.source))
            }
        }
        func isSame(_ one: MarkdownReviewDiff.Row, _ other: MarkdownReviewDiff.Row) -> Bool { words(one) == words(other) }
        if zip(old, next).prefix(row + 1).allSatisfy(isSame), next.count > row { return row }
        let fromEnd = old.count - row
        if next.count >= fromEnd, zip(old.reversed(), next.reversed()).prefix(fromEnd).allSatisfy(isSame) {
            return next.count - fromEnd
        }
        return next.indices.filter { isSame(next[$0], old[row]) }.min { abs($0 - row) < abs($1 - row) } ?? min(row, next.count - 1)
    }

    private func top(of row: Int) -> Double? {
        guard row < Int(shown.children.size), let content = view.content as? UIElement else { return nil }
        let place = try? shown.children.getAt(UInt32(row))?.transformToVisual(content)?.transformPoint(Point(x: 0, y: 0))
        return (place?.y).map(Double.init)
    }

    private var place: (row: Int, into: Double)? {
        let offset = Double(view.verticalOffset)
        guard offset > 1, let row = PlacedRows.last(of: Int(shown.children.size), above: offset, top: top(of:)),
              let top = top(of: row) else { return nil }
        return (row, offset - top)
    }

    func takePlace() {
        guard let start else { return }
        try? view.updateLayout()
        guard let top = top(of: start.row), let element = shown.children.getAt(UInt32(start.row)) as? FrameworkElement else { return }
        _ = try? view.changeView(nil, min(top + min(start.into, element.actualHeight), view.scrollableHeight), nil, true)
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
        HoverHint.show(L10n.string("Show unchanged blocks"), on: button)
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
