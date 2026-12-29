import Foundation
import UWP
import WinUI

@MainActor
enum CodexAnswerCards {
    private static let foldedCount = 3
    private static let side: Double = 16
    private static let gap: Double = 10
    private static let markWidth: Double = 32
    private static let shortestPlace: Double = 96

    static func suggestedTask(_ task: CodexSuggestedTask, links: ConversationLinks) -> FrameworkElement {
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(ConversationStyle.prose(L10n.string("Suggested task"), size: ConversationStyle.calloutSize,
                                                      tone: .tertiary))
        if !task.title.isEmpty {
            let title = ConversationStyle.prose(task.title, size: ConversationStyle.calloutSize)
            title.fontWeight = UWP.FontWeight(weight: 500)
            words.children.append(title)
        }
        let row = columns([.star, .auto], spacing: 12)
        row.children.append(words)
        if let start = links.startSuggestedTask {
            let prompt = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let button = ConversationStyle.grayButton(L10n.string("Use suggestion")) { start(prompt) }
            button.verticalAlignment = .center
            try? Grid.setColumn(button, 1)
            row.children.append(button)
        }
        let card = card(row, edge: WindowsTheme.strongSeparator)
        card.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        try? AutomationProperties.setName(card, [L10n.string("Suggested task"), task.title].filter { !$0.isEmpty }
            .joined(separator: ": "))
        return card
    }

    static func questions(_ questions: [CodexUserQuestion]) -> FrameworkElement {
        let stack = StackPanel()
        stack.spacing = 12
        for question in questions {
            let block = StackPanel()
            block.spacing = 6
            if !question.heading.isEmpty {
                block.children.append(ConversationStyle.text(question.heading, semibold: true))
            }
            if let hint = question.hint {
                block.children.append(ConversationStyle.text(hint, size: ConversationStyle.calloutSize, tone: .secondary))
            }
            for (number, option) in question.options.enumerated() {
                var label = "\(number + 1). \(option.label)"
                if number == question.recommendedIndex { label += " · " + L10n.string("Recommended") }
                block.children.append(ConversationStyle.text(label, size: ConversationStyle.calloutSize))
                if let detail = option.detail {
                    let words = ConversationStyle.text(detail, size: ConversationStyle.calloutSize, tone: .secondary)
                    words.margin = Thickness(left: 18, top: 0, right: 0, bottom: 0)
                    block.children.append(words)
                }
            }
            stack.children.append(block)
        }
        let card = card(stack, edge: WindowsTheme.strongSeparator)
        card.padding = Thickness(left: 16, top: 12, right: 16, bottom: 12)
        try? AutomationProperties.setName(card, L10n.string(questions.count > 1 ? "Questions" : "Question"))
        return card
    }

    static func details(_ summary: UIElement, name: String, isOpen: Bool, body: FrameworkElement,
                        onToggle: @escaping @MainActor (Bool) -> Void) -> (card: FrameworkElement, open: @MainActor () -> Void) {
        let caret = ConversationStyle.caret(isOpen: isOpen, size: 9)
        let row = columns([.auto, .star], spacing: 6)
        row.children.append(caret)
        if let summary = summary as? FrameworkElement { try? Grid.setColumn(summary, 1) }
        row.children.append(summary)
        let toggle = ConversationStyle.disclosure(row, name: name, isOpen: isOpen) { open in
            caret.glyph = open ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
            body.visibility = open ? .visible : .collapsed
            onToggle(open)
        }
        toggle.horizontalAlignment = .stretch
        toggle.horizontalContentAlignment = .stretch
        body.visibility = isOpen ? .visible : .collapsed
        let stack = StackPanel()
        stack.spacing = 8
        stack.children.append(toggle)
        stack.children.append(body)
        let card = card(stack, edge: WindowsTheme.separator)
        card.padding = Thickness(left: 14, top: 12, right: 16, bottom: 12)
        return (card, { toggle.isChecked = true })
    }

    static func reviewComments(_ comments: [CodexReviewComment], links: ConversationLinks, isOpen: Bool = false,
                               onToggle: @escaping @MainActor (Bool) -> Void = { _ in }) -> FrameworkElement {
        let count = comments.count == 1 ? L10n.string("1 comment") : L10n.format("%lld comments", Int64(comments.count))
        let heading = columns([.auto, .star], spacing: gap)
        heading.padding = Thickness(left: side, top: 10, right: side, bottom: 10)
        let mark = Border()
        mark.width = 28
        mark.height = 28
        mark.cornerRadius = ConversationStyle.corners(7)
        mark.background = WindowsTheme.selectedFill.brush
        let icon = ConversationStyle.icon("\u{E90A}", size: 13)
        icon.horizontalAlignment = .center
        mark.child = icon
        heading.children.append(mark)
        let words = ConversationStyle.prose(count)
        words.fontWeight = UWP.FontWeight(weight: 500)
        words.verticalAlignment = .center
        try? Grid.setColumn(words, 1)
        heading.children.append(words)

        let stack = StackPanel()
        stack.children.append(heading)
        for comment in comments.prefix(foldedCount) { add(comment, to: stack, links: links) }
        if comments.count > foldedCount {
            let more = StackPanel()
            more.visibility = isOpen ? .visible : .collapsed
            for comment in comments.dropFirst(foldedCount) { add(comment, to: more, links: links) }
            stack.children.append(more)
            stack.children.append(rule())
            stack.children.append(toggle(hidden: comments.count - foldedCount, more, isOpen: isOpen, onToggle: onToggle))
        }
        let card = card(stack, edge: WindowsTheme.separator)
        try? AutomationProperties.setName(card, count)
        return card
    }

    static func link(to comment: CodexReviewComment, links: ConversationLinks) -> URL? {
        guard links.filesAreOnHost else { return comment.link(relativeTo: links.workspace) }
        let path = comment.file.replacingOccurrences(of: "\\", with: "/")
        let lines = comment.startLine == comment.endLine ? "L\(comment.startLine)" : "L\(comment.startLine)-L\(comment.endLine)"
        return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap { URL(string: "\($0)#\(lines)") }
    }

    private static func add(_ comment: CodexReviewComment, to stack: StackPanel, links: ConversationLinks) {
        stack.children.append(rule())
        stack.children.append(row(comment, links: links))
    }

    private static func row(_ comment: CodexReviewComment, links: ConversationLinks) -> FrameworkElement {
        let location = comment.location(relativeTo: links.workspace)
        let row = columns([.pixel(markWidth), .star, .auto], spacing: gap)
        if let priority = comment.priority {
            let mark = Border()
            mark.borderBrush = WindowsTheme.strongSeparator.brush
            mark.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
            mark.cornerRadius = ConversationStyle.corners(4)
            mark.padding = Thickness(left: 5, top: 0, right: 5, bottom: 1)
            mark.horizontalAlignment = .center
            mark.verticalAlignment = .center
            mark.child = line(priority, size: 11, tone: .secondary)
            row.children.append(mark)
        }
        let title = line(comment.title, size: ConversationStyle.bodySize, tone: .primary)
        title.fontWeight = UWP.FontWeight(weight: 500)
        try? Grid.setColumn(title, 1)
        row.children.append(title)
        let place = MiddleLabel(location, size: ConversationStyle.bodySize, weight: 400, offersWhole: false)
        try? Grid.setColumn(place.view, 2)
        row.children.append(place.view)
        try? title.measure(.init(width: .infinity, height: .infinity))
        let titleWidth = Double(title.desiredSize.width) + 1
        row.sizeChanged.addHandler { _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            let room = Double(change.newSize.width) - markWidth - 2 * gap - titleWidth
            place.view.maxWidth = max(shortestPlace, room)
        }
        let button = ConversationStyle.plainButton(row, name: L10n.format("View %@ in %@", comment.title, location)) {
            if let url = link(to: comment, links: links).flatMap(links.target) { links.open(url) }
        }
        button.cornerRadius = ConversationStyle.corners(0)
        button.padding = Thickness(left: side, top: 0, right: side, bottom: 0)
        SidebarStyle.least(36, of: button)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.verticalContentAlignment = .center
        try? ToolTipService.setToolTip(button, comment.body)
        if let url = link(to: comment, links: links).flatMap(links.target) {
            button.contextFlyout = links.menu(for: url, text: comment.title)
        }
        return button
    }

    private static func toggle(hidden: Int, _ more: StackPanel, isOpen: Bool,
                               onToggle: @escaping @MainActor (Bool) -> Void) -> FrameworkElement {
        let words = line("", size: ConversationStyle.bodySize, tone: .secondary)
        let glyph = { (open: Bool) in open ? ConversationStyle.Glyph.chevronUp : ConversationStyle.Glyph.chevronDown }
        let caret = ConversationStyle.icon(glyph(isOpen), size: 9)
        let title = { (open: Bool) in
            open ? L10n.string("Collapse comments")
                : hidden == 1 ? L10n.string("Show 1 more comment") : L10n.format("Show %lld more comments", Int64(hidden))
        }
        words.text = title(isOpen)
        let button = ConversationStyle.disclosure(ConversationStyle.row([words, caret], spacing: 8), name: title(isOpen),
                                                  isOpen: isOpen) { open in
            words.text = title(open)
            caret.glyph = glyph(open)
            more.visibility = open ? .visible : .collapsed
            onToggle(open)
        }
        for (event, open) in [(button.checked, true), (button.unchecked, false)] {
            event.addHandler { sender, _ in
                if let button = sender as? ToggleButton { try? AutomationProperties.setName(button, title(open)) }
            }
        }
        button.cornerRadius = ConversationStyle.corners(0)
        button.padding = Thickness(left: side, top: 0, right: side, bottom: 0)
        SidebarStyle.least(36, of: button)
        button.horizontalAlignment = .stretch
        return button
    }

    private static func line(_ text: String, size: Double, tone: ConversationStyle.Tone) -> TextBlock {
        let block = ConversationStyle.text(text, size: size, tone: tone, selectable: false, wraps: false)
        block.verticalAlignment = .center
        return block
    }

    private enum Width {
        case auto
        case star
        case pixel(Double)
    }

    private static func columns(_ widths: [Width], spacing: Double) -> Grid {
        let grid = Grid()
        grid.columnSpacing = spacing
        for width in widths {
            let column = ColumnDefinition()
            column.width = switch width {
            case .auto: GridLength(value: 0, gridUnitType: .auto)
            case .star: GridLength(value: 1, gridUnitType: .star)
            case let .pixel(value): GridLength(value: value, gridUnitType: .pixel)
            }
            grid.columnDefinitions.append(column)
        }
        return grid
    }

    private static func card(_ content: UIElement, edge: ThemeColor) -> Border {
        let card = Border()
        card.background = WindowsTheme.subtleFill.brush
        card.borderBrush = edge.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        card.child = content
        return card
    }

    private static func rule() -> Border {
        let rule = Border()
        rule.height = 1
        rule.background = WindowsTheme.separator.brush
        return rule
    }
}
