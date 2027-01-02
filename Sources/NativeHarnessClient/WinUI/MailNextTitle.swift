import Foundation
import UWP
import WinUI

@MainActor
final class MailNextTitle {
    struct Doors {
        var refresh: @MainActor () -> Void
        var newMessage: (@MainActor () -> Void)?
        var toRows: @MainActor () -> Void
    }

    struct State: Equatable {
        var title: WindowsMailListTitle
        var isOpen: Bool
        var isBusy: Bool
        var isFiltered: Bool
        var canWrite: Bool
    }

    private static let height = Double(DesignMailMetrics.listTitle)
    private static let parentShare = 0.35

    let view = Grid()
    let button = Button()
    private let center: MailboxCenter
    private let window: MailWindowState
    private let doors: Doors
    private let log: QAEventLog
    private let line = Grid()
    private let dot = Border()
    private let parent = ComposerParts.label("", size: 14, weight: 400)
    private let between = ComposerParts.glyph("\u{E76C}", size: 8)
    private let name = ComposerParts.label("", size: 14, color: WindowsTheme.text, weight: 600)
    private let count = ConversationStyle.steady(ComposerParts.label("", size: DesignParts.wordSize, weight: 400))
    private let chevron = ComposerParts.glyph("\u{E70D}", size: 9)
    private let busy = Border()
    private let menu = MenuFlyout()
    private var filters: [Bool: Button] = [:]
    private var write: Button?
    private var isMenuOpen = false
    private var afterMenu: (@MainActor () -> Void)?
    private var drawn: State?

    init(center: MailboxCenter, window: MailWindowState, doors: Doors, log: QAEventLog) {
        self.center = center
        self.window = window
        self.doors = doors
        self.log = log
        layOut()
        menu.opening.addHandler { [weak self] _, _ in self?.fill() }
        menu.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.menuClosed() }
        }
    }

    private func layOut() {
        view.columnSpacing = 4
        view.minHeight = Self.height
        view.margin = DesignParts.sides(7, 0, 10, 0)
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto])
        ComposerParts.styleFlat(button, radius: Double(DesignRadiusMetrics.row))
        DesignParts.ring(around: button)
        button.horizontalAlignment = .left
        button.padding = DesignParts.sides(10, 0)
        button.minHeight = Self.height
        KeptKeyboard.name(button, "MailListTitle")
        try? AutomationProperties.setHelpText(button, L10n.string("Mailboxes"))
        button.click.addHandler { [weak self] _, _ in self?.window.showsFolders.toggle() }
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star,
                                    SidebarStyle.auto, SidebarStyle.auto])
        SidebarStyle.gap(7, after: dot)
        SidebarStyle.gap(7, before: [between, count, chevron])
        SidebarStyle.gap(7, after: between)
        for (column, part) in ([dot, parent, between, name, count, chevron] as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        button.content = line
        view.children.append(button)
        busy.verticalAlignment = .center
        try? Grid.setColumn(busy, 1)
        view.children.append(busy)
        if let newMessage = doors.newMessage {
            let write = DesignParts.iconButton(MailParts.Glyph.write, name: L10n.string("New message"),
                                               side: Double(DesignMailMetrics.chip), action: newMessage)
            write.verticalAlignment = .center
            try? Grid.setColumn(write, 2)
            view.children.append(write)
            self.write = write
        }
        for isOn in [false, true] {
            let filter = DesignParts.iconButton("\u{E71C}", name: L10n.string("Filter mail"), isProminent: isOn,
                                                side: Double(DesignMailMetrics.chip)) { [weak self] in self?.openMenu() }
            filter.verticalAlignment = .center
            filter.visibility = isOn ? .collapsed : .visible
            if isOn { try? AutomationProperties.setItemStatus(filter, L10n.string("Selected")) }
            try? Grid.setColumn(filter, 3)
            view.children.append(filter)
            filters[isOn] = filter
        }
        view.sizeChanged.addHandler { [weak self] _, change in
            if let change { self?.parent.maxWidth = (Double(change.newSize.width) * Self.parentShare).rounded() }
        }
    }

    func takeKeyboard() { WindowKeyboard.give(.programmatic, to: button) }

    func target(at point: CGPoint, in root: UIElement) -> MailNextTarget? {
        guard !window.showsFolders, let frame = TaskDrag.frame(of: button, in: root), frame.contains(point) else { return nil }
        return MailNextTarget(frame: frame, radius: 0, opener: .folders)
    }

    func show(_ next: State) {
        guard next != drawn else { return }
        let last = drawn
        drawn = next
        let title = next.isOpen ? WindowsMailListTitle(name: L10n.string("Mailboxes")) : next.title
        if last.map({ $0.isOpen != next.isOpen || $0.title != next.title }) != false { draw(title) }
        if last?.isOpen != next.isOpen {
            chevron.glyph = next.isOpen ? "\u{E70E}" : "\u{E70D}"
            try? AutomationProperties.setItemStatus(button, L10n.string(next.isOpen ? "Expanded" : "Collapsed"))
        }
        if last?.isBusy != next.isBusy {
            busy.child = next.isBusy ? DesignProgressParts.spinner(named: L10n.string("Loading mail…")) : nil
        }
        if last?.isFiltered != next.isFiltered || last?.isOpen != next.isOpen, !isMenuOpen { drawFilter() }
        if let write, last?.canWrite != next.canWrite { ConnectorSetupParts.enable(write, next.canWrite) }
    }

    private func draw(_ title: WindowsMailListTitle) {
        name.text = title.name
        parent.text = title.parent ?? ""
        for part in [parent, between] as [UIElement] { ConnectorSetupParts.show(part, when: title.parent != nil) }
        count.text = title.count.map { "\($0)" } ?? ""
        ConnectorSetupParts.show(count, when: title.count != nil)
        dot.child = title.tint.map { MailNextTint.dot($0) }
        ConnectorSetupParts.show(dot, when: title.tint != nil)
        let path = [title.account, [title.parent, title.name].compactMap(\.self).joined(separator: " › ")].compactMap(\.self)
        try? ToolTipService.setToolTip(button, path.joined(separator: "\n"))
        try? AutomationProperties.setName(button, title.spoken)
    }

    private func drawFilter() {
        guard let drawn, let shown = filters[drawn.isFiltered], let other = filters[!drawn.isFiltered] else { return }
        guard !drawn.isOpen else { return filters.values.forEach { $0.visibility = .collapsed } }
        shown.visibility = .visible
        KeptKeyboard.handOn(from: other, to: shown)
        other.visibility = .collapsed
    }

    private func openMenu() {
        guard let filter = filters.values.first(where: { $0.visibility == .visible }) else { return }
        isMenuOpen = true
        try? menu.showAt(filter)
    }

    private func menuClosed() {
        isMenuOpen = false
        drawFilter()
        let action = afterMenu
        afterMenu = nil
        action?()
    }

    private func fill() {
        menu.items.clear()
        add(L10n.string("Unread"), \.unread)
        add(L10n.string("Starred"), \.starred)
        add(L10n.string("Has attachment"), \.withFiles)
        if center.accounts.contains(where: { center.abilities(of: $0.id).supportsPromotionsSplit }) {
            menu.items.append(MenuFlyoutSeparator())
            let groups = center.groupsPromotions
            menu.items.append(Self.toggle(L10n.string("Group promotions and newsletters"), isOn: groups) { [weak self] in
                self?.group(!groups)
            })
        }
        menu.items.append(MenuFlyoutSeparator())
        menu.items.append(TaskActions.item(L10n.string("Select multiple")) { [weak self] in
            self?.window.picks.start()
            self?.afterMenu = self?.doors.toRows
        })
        menu.items.append(TaskActions.item(L10n.string("Refresh mail")) { [doors] in doors.refresh() })
        DesignMenus.dress(menu, of: .mail)
    }

    private func add(_ title: String, _ path: WritableKeyPath<MailListFilter, Bool>) {
        let isOn = window.filter[keyPath: path]
        menu.items.append(Self.toggle(title, isOn: isOn) { [weak self] in
            guard let self else { return }
            self.window.filter[keyPath: path] = !isOn
            self.window.picks.clear()
            self.log.write("mail list: filter \(WindowsMailList.logWords(self.window.filter))")
        })
    }

    private func group(_ groups: Bool) {
        if !groups, window.mailbox == .promotions { window.show(.allInboxes, in: center) }
        let center = center
        Task { await center.setGroupsPromotions(groups) }
    }

    private static func toggle(_ title: String, isOn: Bool, action: @escaping @MainActor () -> Void) -> ToggleMenuFlyoutItem {
        let item = ToggleMenuFlyoutItem()
        item.text = title
        item.isChecked = isOn
        item.click.addHandler { _, _ in action() }
        return item
    }
}
