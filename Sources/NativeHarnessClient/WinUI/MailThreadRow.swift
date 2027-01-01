import Foundation
import UWP
import WinUI

@MainActor
final class MailThreadRow {
    struct State: Equatable {
        var thread: MailThreadSummary
        var me: String?
        var account: MailAccount?
        var isSetAside: Bool
        var time: String

        var words: String {
            var parts = [MailText.senders(thread, me: me)]
            if thread.isUnread { parts.append(L10n.string("Unread")) }
            parts.append(MailText.subject(thread.subject))
            if let account { parts.append(account.address) }
            parts.append(time)
            return parts.joined(separator: ", ")
        }
    }

    static let avatarSize: Double = 26

    let entry: SidebarItem
    private let look: MailLook
    private let content = Grid()
    private let avatar = Border()
    private let dot = Border()
    private let sender = ComposerParts.label("", color: WindowsTheme.text)
    private let clip = ComposerParts.glyph(MailParts.Glyph.attachment, size: 10)
    private let time = ConversationStyle.steady(ComposerParts.label("", size: 11, weight: 400))
    private let draft: TextBlock
    private let subject: TextBlock
    private let snippet = ComposerParts.label("", size: 12, weight: 400)
    private var drawn: State?

    init() {
        let look = MailLook.current
        let grid = Grid()
        let item = ListViewItem()
        self.look = look
        draft = look.isDesign
            ? ComposerParts.label(L10n.string("Draft"), size: 13, color: WindowsTheme.text, weight: 600)
            : ComposerParts.label(L10n.string("Draft"), size: 12, color: ComposerParts.orange, weight: 600)
        subject = ComposerParts.label("", size: look.isDesign ? 13 : 12.5, color: WindowsTheme.text)
        entry = SidebarItem(view: item, plate: SidebarList.shape(item, around: grid, cornerRadius: look.rowRadius))
        content.margin = Thickness(left: look.rowLeading, top: look.rowAbove, right: 0, bottom: look.rowAbove)
        guard !look.isDesign else {
            clip.fontSize = Double(DesignTypeMetrics.caption)
            time.fontSize = Double(DesignTypeMetrics.caption)
            grid.children.append(content)
            content.children.append(makeWords())
            item.content = grid
            return
        }
        content.columnSpacing = 9
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star])
        grid.children.append(content)
        content.children.append(makeAvatar())
        let words = makeWords()
        try? Grid.setColumn(words, 1)
        content.children.append(words)
        grid.children.append(makeBar())
        item.content = grid
    }

    private func makeAvatar() -> Grid {
        let place = Grid()
        place.verticalAlignment = .top
        place.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        place.children.append(avatar)
        dot.width = 9
        dot.height = 9
        dot.cornerRadius = ConversationStyle.corners(4.5)
        dot.borderBrush = WindowsTheme.innerRail.brush
        dot.borderThickness = Thickness(left: 1.5, top: 1.5, right: 1.5, bottom: 1.5)
        dot.background = WindowsTheme.accent.brush
        dot.horizontalAlignment = .left
        dot.verticalAlignment = .top
        dot.margin = Thickness(left: -2.5, top: -2, right: 0, bottom: 0)
        place.children.append(dot)
        return place
    }

    private func makeSender() -> FrameworkElement {
        guard look.isDesign else { return sender }
        dot.width = 6
        dot.height = 6
        dot.cornerRadius = ConversationStyle.corners(3)
        dot.background = WindowsTheme.accent.brush
        dot.verticalAlignment = .center
        dot.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        let line = Grid()
        line.horizontalAlignment = .left
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        line.children.append(sender)
        try? Grid.setColumn(dot, 1)
        line.children.append(dot)
        return line
    }

    private func makeWords() -> StackPanel {
        let top = Grid()
        SidebarStyle.gap(4, before: [clip, time])
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        for (column, element) in ([makeSender(), clip, time] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(element, Int32(column))
            top.children.append(element)
        }
        let middle = Grid()
        SidebarStyle.gap(4, after: draft)
        SidebarStyle.columns(middle, [SidebarStyle.auto, SidebarStyle.star])
        middle.children.append(draft)
        try? Grid.setColumn(subject, 1)
        middle.children.append(subject)
        let words = StackPanel()
        words.spacing = look.rowLineGap
        for line in [top, middle, snippet] as [UIElement] { words.children.append(line) }
        return words
    }

    private func makeBar() -> Border {
        let bar = Border()
        bar.width = 2.5
        bar.horizontalAlignment = .left
        bar.margin = Thickness(left: 1, top: 7, right: 0, bottom: 7)
        bar.cornerRadius = ConversationStyle.corners(1.25)
        bar.background = WindowsTheme.accent.brush
        bar.isHitTestVisible = false
        bar.visibility = .collapsed
        entry.plate.onChosen = { bar.visibility = $0 ? .visible : .collapsed }
        return bar
    }

    func show(_ state: State) {
        guard state != drawn else { return }
        let thread = state.thread
        if !look.isDesign, drawn?.thread.primarySender != thread.primarySender {
            avatar.child = MailParts.sender(thread.primarySender, size: Self.avatarSize)
        }
        drawn = state
        dot.visibility = thread.isUnread ? .visible : .collapsed
        sender.text = MailText.senders(thread, me: state.me)
        sender.fontWeight = UWP.FontWeight(weight: thread.isUnread ? 600 : look.isDesign ? 400 : 500)
        clip.visibility = thread.hasAttachments ? .visible : .collapsed
        time.text = state.time
        time.foreground = (thread.isUnread && !look.isDesign ? WindowsTheme.accentText : WindowsTheme.secondaryText).brush
        draft.visibility = thread.hasDraft ? .visible : .collapsed
        subject.text = MailText.subject(thread.subject)
        subject.fontWeight = UWP.FontWeight(weight: thread.isUnread ? (look.isDesign ? 500 : 600) : 400)
        snippet.text = state.account.map { "\($0.shortName) · \(thread.snippet)" } ?? thread.snippet
        content.opacity = state.isSetAside ? 0.72 : 1
        try? AutomationProperties.setName(entry.view, state.words)
    }
}
