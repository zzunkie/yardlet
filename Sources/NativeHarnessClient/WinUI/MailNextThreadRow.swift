import Foundation
import UWP
import WinUI

@MainActor
final class MailNextThreadRow {
    struct State: Equatable {
        var thread: MailThreadSummary
        var me: String?
        var account: MailAccount?
        var tint = 0
        var isSetAside = false
        var time: String
        var isPicked: Bool?

        var words: String {
            var parts = [MailText.senders(thread, me: me)]
            if thread.isUnread { parts.append(L10n.string("Unread")) }
            if thread.isStarred { parts.append(L10n.string("Starred")) }
            if thread.hasDraft { parts.append(L10n.string("Draft")) }
            parts.append(MailText.subject(thread.subject))
            if thread.hasAttachments { parts.append(L10n.string("Has attachment")) }
            if let account { parts.append(account.address) }
            parts.append(time)
            return parts.joined(separator: ", ")
        }
    }

    private static let look = MailLook(isDesign: true)
    private static let wordSize = Double(DesignTypeMetrics.control)
    private static let smallSize = Double(DesignTypeMetrics.caption)

    let entry: SidebarItem
    let grid = Grid()
    private let content = Grid()
    private let dot = Border()
    private let sender = ComposerParts.label("", size: wordSize, color: WindowsTheme.text)
    private let time = ConversationStyle.steady(ComposerParts.label("", size: smallSize, weight: 400))
    private let subject = ComposerParts.label("", size: wordSize, color: WindowsTheme.text)
    private let snippet = ComposerParts.label("", size: smallSize, weight: 400)
    private let top = Grid()
    private let middle = Grid()
    private let bottom = Grid()
    private var star: FontIcon?
    private var clip: FontIcon?
    private var draft: TextBlock?
    private var owner: TextBlock?
    private var circle: FontIcon?
    private(set) var drawn: State?
    private var quick: FrameworkElement?

    init() {
        let item = ListViewItem()
        entry = SidebarItem(view: item, plate: SidebarList.shape(item, around: grid, cornerRadius: Self.look.rowRadius))
        grid.background = SidebarStyle.clear
        content.margin = DesignParts.sides(Self.look.rowLeading, Self.look.rowAbove, 3)
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star])
        dot.width = 6
        dot.height = 6
        dot.cornerRadius = ConversationStyle.corners(3)
        dot.background = WindowsTheme.accent.brush
        dot.verticalAlignment = .center
        dot.margin = DesignParts.sides(6, 0, 0)
        let name = Grid()
        name.horizontalAlignment = .left
        SidebarStyle.columns(name, [SidebarStyle.star, SidebarStyle.auto])
        name.children.append(sender)
        Self.put(dot, in: name, at: 1)
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto])
        SidebarStyle.gap(6, before: [time])
        top.children.append(name)
        Self.put(time, in: top, at: 3)
        SidebarStyle.columns(middle, [SidebarStyle.auto, SidebarStyle.star])
        Self.put(subject, in: middle, at: 1)
        SidebarStyle.columns(bottom, [SidebarStyle.star, SidebarStyle.auto])
        bottom.children.append(snippet)
        let words = ConnectorSetupParts.column(spacing: Self.look.rowLineGap, [top, middle, bottom])
        Self.put(words, in: content, at: 1)
        grid.children.append(content)
        item.content = grid
    }

    private static func put(_ part: FrameworkElement, in grid: Grid, at column: Int32) {
        try? Grid.setColumn(part, column)
        grid.children.append(part)
    }

    func show(_ state: State) {
        guard state != drawn else { return }
        drawn = state
        let thread = state.thread
        sender.text = MailText.senders(thread, me: state.me)
        sender.fontWeight = UWP.FontWeight(weight: thread.isUnread ? 600 : 400)
        dot.visibility = thread.isUnread ? .visible : .collapsed
        time.text = state.time
        subject.text = MailText.subject(thread.subject)
        subject.fontWeight = UWP.FontWeight(weight: thread.isUnread ? 500 : 400)
        snippet.text = thread.snippet
        showMark(&star, MailParts.Glyph.starred, at: 1, when: thread.isStarred)
        showMark(&clip, MailParts.Glyph.attachment, at: 2, when: thread.hasAttachments)
        showDraft(thread.hasDraft)
        showOwner(state.account, tint: state.tint)
        showPick(state.isPicked)
        content.opacity = state.isSetAside ? 0.72 : 1
        fadeEnd()
        try? AutomationProperties.setName(entry.view, state.words)
        try? AutomationProperties.setItemStatus(entry.view, state.isPicked == true ? L10n.string("Selected") : "")
    }

    private func showMark(_ mark: inout FontIcon?, _ glyph: String, at column: Int32, when isShown: Bool) {
        if isShown, mark == nil {
            let made = ComposerParts.glyph(glyph, size: Self.smallSize)
            made.verticalAlignment = .center
            made.margin = DesignParts.sides(6, 0, 0)
            try? AutomationProperties.setAccessibilityView(made, .raw)
            Self.put(made, in: top, at: column)
            mark = made
        }
        mark?.visibility = isShown ? .visible : .collapsed
    }

    private func showDraft(_ isShown: Bool) {
        if isShown, draft == nil {
            let made = ComposerParts.label(L10n.string("Draft"), size: Self.wordSize, color: WindowsTheme.text, weight: 600)
            SidebarStyle.gap(4, after: made)
            middle.children.append(made)
            draft = made
        }
        draft?.visibility = isShown ? .visible : .collapsed
    }

    private func showOwner(_ account: MailAccount?, tint: Int) {
        if account != nil, owner == nil {
            let made = ComposerParts.label("", size: Self.smallSize, weight: 500)
            SidebarStyle.gap(8, before: [made])
            made.maxWidth = TextScale.shared.value.width(110, holding: Self.smallSize)
            Self.put(made, in: bottom, at: 1)
            owner = made
        }
        owner?.visibility = account == nil ? .collapsed : .visible
        guard let account else { return }
        owner?.text = account.shortName
        owner?.foreground = MailNextTint.ink(at: tint).brush
    }

    private func showPick(_ isPicked: Bool?) {
        if isPicked != nil, circle == nil {
            let made = ComposerParts.glyph("", size: 15)
            made.verticalAlignment = .center
            SidebarStyle.gap(10, after: made)
            try? AutomationProperties.setAccessibilityView(made, .raw)
            content.children.append(made)
            circle = made
        }
        circle?.visibility = isPicked == nil ? .collapsed : .visible
        circle?.glyph = isPicked == true ? "\u{EC61}" : "\u{EA3A}"
        circle?.foreground = (isPicked == true ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        entry.plate.isMarked = isPicked == true
    }

    func take(_ actions: FrameworkElement) {
        guard quick == nil else { return }
        quick = actions
        grid.children.append(actions)
        fadeEnd()
    }

    func giveBack() {
        guard let quick else { return }
        self.quick = nil
        var index: UInt32 = 0
        if grid.children.indexOf(quick, &index) { grid.children.removeAt(index) }
        fadeEnd()
    }

    private func fadeEnd() {
        let share: Double = quick == nil ? 1 : 0
        for part in [star, clip, time].compactMap(\.self) as [UIElement] where part.opacity != share { part.opacity = share }
    }
}
