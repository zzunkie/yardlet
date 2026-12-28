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
    private let content = Grid()
    private let avatar = Border()
    private let dot = Border()
    private let sender = ComposerParts.label("", color: WindowsTheme.text)
    private let clip = ComposerParts.glyph(MailParts.Glyph.attachment, size: 10)
    private let time = ConversationStyle.steady(ComposerParts.label("", size: 11, weight: 400))
    private let draft = ComposerParts.label(L10n.string("Draft"), size: 12, color: ComposerParts.orange, weight: 600)
    private let subject = ComposerParts.label("", size: 12.5, color: WindowsTheme.text)
    private let snippet = ComposerParts.label("", size: 12, weight: 400)
    private var drawn: State?

    init() {
        let grid = Grid()
        let item = ListViewItem()
        entry = SidebarItem(view: item, plate: SidebarList.shape(item, around: grid, cornerRadius: 8))
        content.columnSpacing = 9
        content.margin = Thickness(left: 8, top: 8, right: 0, bottom: 8)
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

    private func makeWords() -> StackPanel {
        let top = Grid()
        SidebarStyle.gap(4, before: [clip, time])
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        for (column, element) in ([sender, clip, time] as [FrameworkElement]).enumerated() {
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
        words.spacing = 2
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
        if drawn?.thread.primarySender != thread.primarySender {
            avatar.child = MailParts.sender(thread.primarySender, size: Self.avatarSize)
        }
        drawn = state
        dot.visibility = thread.isUnread ? .visible : .collapsed
        sender.text = MailText.senders(thread, me: state.me)
        sender.fontWeight = UWP.FontWeight(weight: thread.isUnread ? 600 : 500)
        clip.visibility = thread.hasAttachments ? .visible : .collapsed
        time.text = state.time
        time.foreground = (thread.isUnread ? WindowsTheme.accentText : WindowsTheme.secondaryText).brush
        draft.visibility = thread.hasDraft ? .visible : .collapsed
        subject.text = MailText.subject(thread.subject)
        subject.fontWeight = UWP.FontWeight(weight: thread.isUnread ? 600 : 400)
        snippet.text = state.account.map { "\($0.shortName) · \(thread.snippet)" } ?? thread.snippet
        content.opacity = state.isSetAside ? 0.72 : 1
        try? AutomationProperties.setName(entry.view, state.words)
    }
}
