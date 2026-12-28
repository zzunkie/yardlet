import Foundation
import UWP
import WinUI

@MainActor
enum FileChangeView {
    static let visibleLineLimit = 14
    private static var lineHeight: Double { CodeFont.shared.height(18).rounded() }

    static func diffBox(_ row: CodexFileChangeCardProjection.Row, title: String, handoff: CodexChangeHandoff? = nil,
                        links: ConversationLinks = ConversationLinks()) -> UIElement {
        var changes: (@MainActor () -> Void)?
        if let open = links.openChanges { changes = { open(row.displayPath) } }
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
        for line in lines { stack.children.append(lineView(line, gutter: gutter)) }
        let scroller = ScrollViewer()
        scroller.horizontalScrollBarVisibility = .auto
        scroller.horizontalScrollMode = .enabled
        if lines.count > visibleLineLimit {
            scroller.height = Double(visibleLineLimit) * lineHeight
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
