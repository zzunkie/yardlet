import Foundation
import UWP
import WinUI

struct PreviewLineBlocks: Equatable {
    static let length = 20
    static let atOnce = 60

    let count: Int

    var blocks: Int { (count + Self.length - 1) / Self.length }

    func lines(of block: Int) -> Range<Int> { block * Self.length..<min(count, (block + 1) * Self.length) }

    func near(_ offset: Double, viewport: Double, lineHeight: Double) -> Range<Int> {
        let height = lineHeight * Double(Self.length)
        guard blocks > 0, height > 0 else { return 0..<0 }
        let first = min(blocks - 1, max(0, Int((offset - viewport) / height)))
        let end = min(blocks, Int(((offset + viewport * 2) / height).rounded(.up)))
        return first..<max(first + 1, end)
    }

    static func files(from start: Int, of count: Int, lines: (Int) -> Int) -> Int {
        var end = start, drawn = 0
        while end < count {
            drawn += min(lines(end), length * 2)
            if end > start, drawn > atOnce { break }
            end += 1
        }
        return end
    }
}

@MainActor
private final class PreviewLines {
    private let lines: [CodexFileChangeCardProjection.Preview.Line]
    private let blocks: PreviewLineBlocks
    private let lineHeight: Double
    private let make: @MainActor (CodexFileChangeCardProjection.Preview.Line) -> UIElement
    private var frames: [Border] = []
    private var drawn: Set<Int> = []

    init(_ lines: [CodexFileChangeCardProjection.Preview.Line], lineHeight: Double, in stack: StackPanel,
         make: @escaping @MainActor (CodexFileChangeCardProjection.Preview.Line) -> UIElement) {
        self.lines = lines
        blocks = PreviewLineBlocks(count: lines.count)
        self.lineHeight = lineHeight
        self.make = make
        for block in 0..<blocks.blocks {
            let frame = Border()
            frame.height = Double(blocks.lines(of: block).count) * lineHeight
            ScreenReader.gather(frame)
            frames.append(frame)
            stack.children.append(frame)
        }
    }

    func draw(near offset: Double, viewport: Double) {
        for block in blocks.near(offset, viewport: viewport, lineHeight: lineHeight) where drawn.insert(block).inserted {
            let stack = StackPanel()
            for line in lines[blocks.lines(of: block)] { stack.children.append(make(line)) }
            frames[block].child = stack
        }
    }

    func nameRest() {
        for block in frames.indices where !drawn.contains(block) {
            let rest = Border()
            try? AutomationProperties.setName(rest, L10n.format("%lld more lines", Int64(blocks.lines(of: block).count)))
            frames[block].child = rest
        }
    }
}

@MainActor
enum FileChangeView {
    static let visibleLineLimit = 14
    private static var lineHeight: Double { CodeFont.shared.height(18).rounded() }

    static func diffBox(_ row: CodexFileChangeCardProjection.Row, title: String, handoff: CodexChangeHandoff? = nil,
                        links: ConversationLinks = ConversationLinks()) -> UIElement {
        var row = row
        if row.preview == .available { row.precomputedPreview = row.previewLines }
        let place = row.displayPath
        var changes: (@MainActor () -> Void)?
        if let open = links.openChanges { changes = { open(place) } }
        var content: [UIElement] = []
        switch row.preview {
        case .missing:
            break
        case .tooLarge:
            content.append(notice(L10n.string("Diff too large to preview"), openChanges: changes))
        case .available:
            let preview = row.previewLines
            if preview.lines.isEmpty {
                content.append(notice(L10n.string(row.kind == .delete ? "Contents deleted" : "No changes")))
            } else {
                content.append(lines(preview.lines))
                if preview.hiddenLineCount > 0 {
                    content.append(rule())
                    content.append(notice(L10n.format("%lld more lines", Int64(preview.hiddenLineCount)), openChanges: changes))
                }
            }
        }
        var summary: [UIElement] = []
        if let lineCounts = row.lineCounts { summary.append(counts(lineCounts, size: ConversationStyle.captionSize)) }
        return box(title: title, link: row.location(handoff), links: links, summary: summary, content: content)
    }

    static func put(_ rows: [CodexFileChangeCardProjection.Row], in stack: StackPanel, from start: Int = 0, at place: UInt32? = nil,
                    box: @escaping @MainActor (CodexFileChangeCardProjection.Row) -> UIElement) {
        var rows = rows
        func lines(of index: Int) -> Int {
            guard rows[index].preview == .available else { return 1 }
            let preview = rows[index].previewLines
            rows[index].precomputedPreview = preview
            return preview.lines.count
        }
        let end = PreviewLineBlocks.files(from: start, of: rows.count, lines: lines)
        var place = place ?? stack.children.size
        for row in rows[start..<end] {
            stack.children.insertAt(place, box(row))
            place += 1
        }
        guard end < rows.count else { return }
        let next = PreviewLineBlocks.files(from: end, of: rows.count, lines: lines) - end
        let title = L10n.format("Show %lld more", Int64(next))
        let words = ConversationStyle.text(title, size: ConversationStyle.captionSize, tone: .secondary,
                                           selectable: false, wraps: false)
        let more = ConversationStyle.plainButton(words, name: title) {}
        more.click.addHandler { [rows] sender, _ in
            var index: UInt32 = 0
            guard let more = sender as? Button, let stack = more.parent as? StackPanel, stack.children.indexOf(more, &index)
            else { return }
            let keyboard = KeptKeyboard(in: stack)
            stack.children.removeAt(index)
            put(rows, in: stack, from: end, at: index, box: box)
            keyboard?.restore(in: stack)
        }
        stack.children.insertAt(place, more)
    }

    static func box(title: String, link: URL? = nil, links: ConversationLinks = ConversationLinks(), summary: [UIElement],
                    content: [UIElement]) -> UIElement {
        let label = MiddleLabel(title, size: ConversationStyle.captionSize, color: WindowsTheme.text, weight: 400).view
        var name: FrameworkElement = label
        if let link = link.flatMap(links.target) {
            let open = ConversationStyle.plainButton(label, name: title) { links.open(link) }
            open.margin = Thickness(left: -2, top: 0, right: -2, bottom: 0)
            open.contextFlyout = links.menu(for: link, text: title)
            name = open
        }
        name.verticalAlignment = .center
        let header = ConversationWorkLines.wordsRow([(name, true)] + summary.map { ($0, false) })
        header.margin = Thickness(left: 10, top: 5, right: 10, bottom: 5)
        let stack = StackPanel()
        stack.children.append(header)
        if !content.isEmpty { stack.children.append(rule()) }
        for element in content { stack.children.append(element) }
        let frame = Border()
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(8)
        stack.margin = Thickness(left: -1, top: -1, right: -1, bottom: -1)
        frame.child = stack
        try? AutomationProperties.setName(frame, title)
        return frame
    }

    static func counts(_ counts: CodexFileChangeCardProjection.LineCounts, size: Double) -> UIElement {
        let added = ConversationStyle.text("+\(counts.additions)", size: size, selectable: false, wraps: false)
        added.foreground = ConversationStyle.green.solid.brush
        let removed = ConversationStyle.text("−\(counts.deletions)", size: size, selectable: false, wraps: false)
        removed.foreground = ConversationStyle.red.solid.brush
        ConversationStyle.steadyDigits(added, removed)
        let row = ConversationStyle.row([added, removed], spacing: 4)
        row.verticalAlignment = .center
        try? AutomationProperties.setName(row, "+\(counts.additions) −\(counts.deletions)")
        return row
    }

    static func lines(_ lines: [CodexFileChangeCardProjection.Preview.Line]) -> UIElement {
        let largest = lines.compactMap(\.number).max()
        let gutter = largest.map { Double(max(String($0).count, 2)) * CodeFont.shared.height(7.5) + 10 } ?? 6
        let stack = StackPanel()
        let height = lineHeight, viewport = Double(visibleLineLimit) * height
        let preview = PreviewLines(lines, lineHeight: height, in: stack) { lineView($0, gutter: gutter) }
        preview.draw(near: 0, viewport: viewport)
        preview.nameRest()
        let scroller = ScrollViewer()
        scroller.horizontalScrollBarVisibility = .auto
        scroller.horizontalScrollMode = .enabled
        if lines.count > visibleLineLimit {
            scroller.height = viewport
            scroller.viewChanged.addHandler { sender, _ in
                guard let scroller = sender as? ScrollViewer else { return }
                preview.draw(near: scroller.verticalOffset, viewport: viewport)
            }
            scroller.verticalScrollBarVisibility = .auto
        } else {
            scroller.verticalScrollBarVisibility = .disabled
            scroller.verticalScrollMode = .disabled
        }
        scroller.content = stack
        return scroller
    }

    private static func lineView(_ line: CodexFileChangeCardProjection.Preview.Line, gutter: Double) -> UIElement {
        let frame = Border()
        frame.height = lineHeight
        frame.horizontalAlignment = .stretch
        if line.kind == .separator {
            guard !line.text.isEmpty else {
                let separator = rule()
                separator.margin = Thickness(left: 10, top: 0, right: 10, bottom: 0)
                separator.verticalAlignment = .center
                frame.child = separator
                return frame
            }
            let caption = ConversationStyle.text(line.text, size: ConversationStyle.captionSize, tone: .secondary,
                                                 wraps: false)
            caption.margin = Thickness(left: 10, top: 0, right: 10, bottom: 0)
            caption.verticalAlignment = .center
            frame.child = caption
            if line.id > 0 {
                frame.borderBrush = WindowsTheme.separator.brush
                frame.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
            }
            return frame
        }
        switch line.kind {
        case .addition: frame.background = ConversationStyle.green.opacity(0.1).brush
        case .deletion: frame.background = ConversationStyle.red.opacity(0.1).brush
        case .context, .separator: break
        }
        let number = code(line.number.map(String.init) ?? "", tone: .tertiary)
        number.width = gutter
        number.textAlignment = .right
        let mark = code(line.kind == .addition ? "+" : line.kind == .deletion ? "-" : "", tone: .primary)
        mark.width = 16
        mark.textAlignment = .center
        switch line.kind {
        case .addition: mark.foreground = ConversationStyle.green.solid.brush
        case .deletion: mark.foreground = ConversationStyle.red.solid.brush
        case .context, .separator: break
        }
        let text = code(line.text.isEmpty ? " " : line.text, tone: line.kind == .context ? .secondary : .primary)
        text.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: text)
        text.margin = Thickness(left: 0, top: 0, right: 10, bottom: 0)
        let row = ConversationStyle.row([number, mark, text], spacing: 0)
        row.verticalAlignment = .center
        frame.child = row
        return frame
    }

    private static func code(_ string: String, tone: ConversationStyle.Tone) -> TextBlock {
        let block = ConversationStyle.text(string.withoutTrailingReturn, size: ConversationStyle.smallCodeSize, tone: tone,
                                           selectable: false, wraps: false)
        block.textTrimming = .none
        block.fontFamily = ConversationStyle.codeFont()
        block.verticalAlignment = .center
        return block
    }

    private static func notice(_ text: String, openChanges: (@MainActor () -> Void)? = nil) -> UIElement {
        let block = ConversationStyle.prose(text, size: ConversationStyle.captionSize, tone: .secondary)
        let margin = Thickness(left: 10, top: 8, right: 10, bottom: 8)
        guard let openChanges else {
            block.margin = margin
            return block
        }
        let words = ConversationStyle.text(L10n.string("Open in Changes"), size: ConversationStyle.captionSize,
                                           selectable: false, wraps: false)
        words.foreground = WindowsTheme.accentText.brush
        let open = HyperlinkButton()
        open.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        open.content = words
        try? AutomationProperties.setName(open, L10n.string("Open in Changes"))
        open.click.addHandler { _, _ in openChanges() }
        block.verticalAlignment = .center
        let row = ConversationStyle.row([block, open], shortening: 0, spacing: 8)
        row.margin = margin
        return row
    }

    private static func rule() -> Border {
        let rule = Border()
        rule.height = 1
        rule.background = WindowsTheme.separator.brush
        return rule
    }
}
