import Foundation
import UWP
import WinUI

@MainActor
enum TaskMessageView {
    private typealias Metrics = DesignTaskMessageMetrics

    static let clip = ConversationMessageClip(lineCount: Metrics.lines + 1)

    static func view(_ message: TaskMessage, text: String, from sender: TaskMessageSender, opens: ConversationMessages.Sender?,
                     texts: FindableTexts?, fold: ConversationMessages.Fold) -> Grid {
        let stack = StackPanel()
        stack.spacing = 7
        stack.children.append(header(sender, opens: sender.openableTaskID == nil ? nil : opens))
        stack.children.append(box(text, texts: texts, fold: fold))
        for quote in message.quotes { stack.children.append(ConversationMessages.quoted(quote)) }
        let area = Grid()
        let column = ColumnDefinition()
        column.width = SidebarStyle.star
        column.maxWidth = Double(Metrics.maximumWidth)
        area.columnDefinitions.append(column)
        area.children.append(stack)
        try? AutomationProperties.setName(area, label(of: message, from: sender))
        return area
    }

    nonisolated static func label(of message: TaskMessage, from sender: TaskMessageSender) -> String {
        guard sender.name != L10n.string("Another task") else { return message.senderLabel }
        return L10n.format("Sent from %@", sender.name)
    }

    nonisolated static func shown(_ text: String) -> String {
        String(text.reversed().drop(while: \.isWhitespace).reversed())
    }

    private static func box(_ text: String, texts: FindableTexts?, fold: ConversationMessages.Fold) -> UIElement {
        let box = Border()
        box.borderBrush = WindowsTheme.separator.brush
        box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        box.cornerRadius = ConversationStyle.corners(Double(Metrics.radius))
        let side = Double(Metrics.paddingX) - 1, above = Double(Metrics.paddingY) - 1
        box.padding = Thickness(left: side, top: above, right: side, bottom: above)
        box.child = ConversationMessages.clipped(shown(text), clip: clip, lines: Metrics.lines, texts: texts, choice: fold)
        return HoverCopy.over(box, [HoverCopy(title: L10n.string("Copy message")) { text }])
    }

    private static func header(_ sender: TaskMessageSender, opens: ConversationMessages.Sender?) -> Grid {
        let words = MiddleLabel(sender.name, size: Double(DesignTypeMetrics.control), color: WindowsTheme.text, weight: 600,
                                offersWhole: opens == nil)
        var parts: [(element: UIElement, shrinks: Bool)] = [(face(sender), false), (name(words.view, of: sender, opens: opens), true)]
        if let detail = sender.detail {
            let label = MiddleLabel(detail, size: ConversationStyle.captionSize, weight: 400, ending: .words).view
            label.maxWidth = 220
            parts.append((label, false))
        }
        return ConversationWorkLines.wordsRow(parts, spacing: 3)
    }

    private static func name(_ words: Grid, of sender: TaskMessageSender, opens: ConversationMessages.Sender?) -> FrameworkElement {
        let room = Thickness(left: 4, top: 2, right: 4, bottom: 2)
        guard let opens else {
            words.margin = room
            return words
        }
        let (link, links) = (opens.link, opens.links)
        let button = ConversationStyle.plainButton(words, name: sender.name) { links.open(link) }
        button.padding = room
        try? ToolTipService.setToolTip(button, L10n.string("Open the task that sent this message"))
        try? AutomationProperties.setHelpText(button, L10n.string("Opens the task that sent this message"))
        button.contextFlyout = links.menu(for: link, text: sender.name)
        return button
    }

    private static func face(_ sender: TaskMessageSender) -> FrameworkElement {
        let size = Double(Metrics.face)
        let face: FrameworkElement = switch sender.face {
        case let .harness(harness): logo(of: harness, size: size)
        case .bot: initial(of: sender.name, size: size)
        case .task: ConversationStyle.icon("\u{E8F2}", size: size * 0.75)
        case .schedule: ConversationStyle.icon(ConversationStyle.Glyph.clock, size: size * 0.75)
        case .externalAgent: ConversationStyle.icon("\u{E968}", size: size * 0.75)
        }
        SidebarStyle.leastSquare(size, of: face)
        face.verticalAlignment = .center
        try? AutomationProperties.setAccessibilityView(face, .raw)
        return face
    }

    private static func logo(of harness: HarnessKind, size: Double) -> FrameworkElement {
        if let logo = HarnessIcon.element(for: harness, size: size) { return logo }
        return HarnessIcon.tile(for: harness, size: size)
    }

    private static func initial(of name: String, size: Double) -> Border {
        let letter = ConversationStyle.text(name.first.map { String($0).uppercased() } ?? "·", size: size / 2, tone: .secondary,
                                            semibold: true, selectable: false, wraps: false)
        letter.horizontalAlignment = .center
        letter.verticalAlignment = .center
        let circle = Border()
        circle.background = WindowsTheme.selectedFill.brush
        circle.cornerRadius = ConversationStyle.corners(size / 2)
        circle.child = letter
        return circle
    }
}
