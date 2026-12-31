import Foundation
import UWP
import WinUI

@MainActor
final class MarkdownStack {
    private static let blocksInPart = 40

    let view = StackPanel()
    private var parts: [StackPanel] = []
    private let tone: ConversationStyle.Tone
    private let place: MarkdownView.Place
    private var shown: [(block: TranscriptMarkdownBlock, drawn: MarkdownView.Drawn)] = []

    init(tone: ConversationStyle.Tone, at place: MarkdownView.Place) {
        self.tone = tone
        self.place = place
        view.spacing = MarkdownView.blockSpacing
    }

    func show(_ blocks: [TranscriptMarkdownBlock]) {
        var same = zip(blocks, shown).prefix { $0 == $1.block }.count
        if same < blocks.count, same < shown.count, shown[same].drawn.grow?(blocks[same]) == true {
            shown[same].block = blocks[same]
            same += 1
        }
        if same < shown.count {
            while shown.count > same { removeLast() }
            place.texts?.remove(under: place.path, from: same)
        }
        for (index, block) in blocks.enumerated().dropFirst(same) {
            let drawn = MarkdownView.drawn(block, tone: tone, at: place.inside(index))
            if let element = drawn.element { panel(for: index).children.append(element) }
            shown.append((block, drawn))
        }
    }

    private func removeLast() {
        guard let last = shown.popLast() else { return }
        if last.drawn.element != nil { panel(for: shown.count).children.removeAtEnd() }
        while parts.count > max(0, shown.count - 1) / Self.blocksInPart {
            parts.removeLast()
            view.children.removeAtEnd()
        }
    }

    private func panel(for index: Int) -> StackPanel {
        let part = index / Self.blocksInPart
        guard part > 0 else { return view }
        while part > parts.count {
            let next = StackPanel()
            next.spacing = view.spacing
            if parts.isEmpty { ScreenReader.gather(view) }
            ScreenReader.gather(next)
            parts.append(next)
            view.children.append(next)
        }
        return parts[part - 1]
    }
}

@MainActor
final class MarkdownList {
    private struct Entry: Equatable {
        let mark: String
        let item: TranscriptMarkdownListItem
    }

    let view = Grid()
    private let tone: ConversationStyle.Tone
    private let place: MarkdownView.Place
    private var shown: [(entry: Entry, content: MarkdownStack)] = []

    init(tone: ConversationStyle.Tone, at place: MarkdownView.Place) {
        self.tone = tone
        self.place = place
        for width in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star)] {
            let column = ColumnDefinition()
            column.width = width
            view.columnDefinitions.append(column)
        }
        ScreenReader.gather(view)
    }

    func show(_ block: TranscriptMarkdownBlock) -> Bool {
        switch block {
        case let .unorderedList(items, isLoose):
            show(items.map { Entry(mark: $0.checked.map { $0 ? "☑" : "☐" } ?? "•", item: $0) }, isLoose: isLoose)
        case let .orderedList(start, items, isLoose):
            show(items.enumerated().map { Entry(mark: "\(start + $0.offset).", item: $0.element) }, isLoose: isLoose)
        default:
            return false
        }
        return true
    }

    private func show(_ entries: [Entry], isLoose: Bool) {
        view.rowSpacing = isLoose ? MarkdownView.blockSpacing : ConversationStyle.proseLineSpacing
        var same = zip(entries, shown).prefix { $0 == $1.entry }.count
        if same < entries.count, same < shown.count, entries[same].mark == shown[same].entry.mark {
            shown[same].entry = entries[same]
            shown[same].content.show(entries[same].item.blocks)
            same += 1
        }
        if same < shown.count {
            for _ in shown[same...] {
                view.children.removeAtEnd()
                view.children.removeAtEnd()
                view.rowDefinitions.removeAtEnd()
            }
            shown.removeSubrange(same...)
            place.texts?.remove(under: place.path, from: same)
        }
        for entry in entries.dropFirst(same) { append(entry) }
    }

    private func append(_ entry: Entry) {
        let index = shown.count
        let row = RowDefinition()
        row.height = GridLength(value: 0, gridUnitType: .auto)
        view.rowDefinitions.append(row)
        let mark = ConversationStyle.text(entry.mark, tone: .secondary, selectable: false, wraps: false)
        ConversationStyle.steadyDigits(mark)
        if entry.item.checked != nil {
            mark.fontFamily = FontFamily("Segoe UI Symbol")
            mark.isColorFontEnabled = false
        }
        mark.lineHeight = ConversationStyle.proseLineHeight(ConversationStyle.bodySize)
        mark.margin = Thickness(left: 0, top: 0, right: 9, bottom: 0)
        mark.horizontalAlignment = .right
        try? Grid.setRow(mark, Int32(index))
        view.children.append(mark)
        let content = MarkdownStack(tone: tone, at: place.item(index, marked: entry.mark))
        content.show(entry.item.blocks)
        try? Grid.setRow(content.view, Int32(index))
        try? Grid.setColumn(content.view, 1)
        view.children.append(content.view)
        shown.append((entry, content))
    }
}
