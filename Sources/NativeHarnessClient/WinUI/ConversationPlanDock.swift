import Foundation
import UWP
import WinUI

@MainActor
final class ConversationPlanDock {
    let view = Border()
    var onLoseKeyboard: @MainActor () -> Void = {}
    private let header = Button()
    private let headline = ConversationStyle.text("", size: 13, selectable: false, wraps: false)
    private let count = ConversationStyle.text("", size: 13, tone: .secondary, selectable: false, wraps: false)
    private let chevron = ComposerParts.glyph(ConversationStyle.Glyph.chevronDown, size: 10)
    private let body = StackPanel()
    private let list = StackPanel()
    private var shown: (plan: ConversationPlan, turnID: String)?
    private var isExpanded = false

    init() {
        view.background = WindowsTheme.elevated.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        WindowsTheme.conversationColumn(view, bottom: 4)
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, L10n.string("Task checklist"))

        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        headline.textTrimming = .characterEllipsis
        ConversationStyle.steadyDigits(count)
        for (column, part) in ([ComposerParts.glyph(ConversationStyle.Glyph.list, size: 13), headline, count, chevron]
            as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        header.content = line
        ComposerParts.styleFlat(header, pointerOver: ComposerParts.clear, pressed: ComposerParts.clear,
                                radius: WindowsTheme.panelCornerRadius)
        header.horizontalAlignment = .stretch
        header.horizontalContentAlignment = .stretch
        header.padding = Thickness(left: 12, top: 4, right: 12, bottom: 4)
        header.minHeight = 30
        header.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.isExpanded.toggle()
            self.open()
        }

        let separator = Border()
        separator.height = 1
        separator.background = WindowsTheme.separator.brush
        body.children.append(separator)
        let scroller = ScrollViewer()
        scroller.maxHeight = 160
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        list.spacing = 8
        list.padding = Thickness(left: 12, top: 8, right: 12, bottom: 8)
        scroller.content = list
        body.children.append(scroller)
        let column = StackPanel()
        column.children.append(header)
        column.children.append(body)
        view.child = column
        open()
    }

    func show(_ plan: ConversationPlan?, of turnID: String?) {
        guard let plan, let turnID else {
            shown = nil
            if KeptKeyboard(in: view) != nil { onLoseKeyboard() }
            view.visibility = .collapsed
            return
        }
        guard shown?.plan != plan || shown?.turnID != turnID else { return }
        if shown?.turnID != turnID {
            isExpanded = false
            open()
        }
        shown = (plan, turnID)
        view.visibility = .visible
        headline.text = plan.headlineStep?.text ?? ""
        count.text = "\(plan.completedCount)/\(plan.steps.count)"
        list.children.clear()
        if let explanation = plan.explanation, !explanation.isEmpty {
            list.children.append(ConversationStyle.prose(explanation, size: 13, tone: .secondary))
        }
        for step in plan.steps { list.children.append(Self.row(step)) }
        describe()
    }

    private func open() {
        body.visibility = isExpanded ? .visible : .collapsed
        chevron.glyph = isExpanded ? "\u{E70E}" : ConversationStyle.Glyph.chevronDown
        describe()
    }

    private func describe() {
        try? AutomationProperties.setName(header, [L10n.string("Task checklist"), headline.text, count.text].joined(separator: ", "))
        try? AutomationProperties.setItemStatus(header, L10n.string(isExpanded ? "Expanded" : "Collapsed"))
    }

    private static func row(_ step: ConversationPlan.Step) -> UIElement {
        let isCurrent = step.status == .inProgress, isDone = step.status == .completed
        let glyph = isDone ? "\u{EC61}" : isCurrent ? ConversationStyle.Glyph.circleFill : ConversationStyle.Glyph.circle
        let color = isDone ? SidebarStyle.green : isCurrent ? WindowsTheme.accent : WindowsTheme.secondaryText
        let icon = ComposerParts.glyph(glyph, size: 11, color: color)
        icon.verticalAlignment = .top
        icon.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        let words = ConversationStyle.prose(step.text, size: 13, tone: isDone ? .secondary : .primary, semibold: isCurrent)
        if isDone { words.textDecorations = .strikethrough }
        let state = L10n.string(isCurrent ? "In progress" : isDone ? "Completed" : "Pending")
        try? AutomationProperties.setItemStatus(words, state)
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.sign(13, size: 11), SidebarStyle.star])
        row.children.append(icon)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        return row
    }
}
