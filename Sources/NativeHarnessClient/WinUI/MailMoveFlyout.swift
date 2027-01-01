import Foundation
import UWP
import WinUI

@MainActor
final class MailMoveFlyout {
    private static let row: Double = 32
    private static let signRoom: Double = 18
    private static let signGap: Double = 9
    private static let side: Double = 10
    private static let longest: Double = 300
    private static let near: Double = 200

    private let center: MailboxCenter
    private let window: MailWindowState
    private let flyout = Flyout()
    private let content = StackPanel()
    private let field = DesignEntry(L10n.string("Find a mailbox"), kind: .search)
    private let scroller = ScrollViewer()
    private let list = StackPanel()
    private let spam = StackPanel()
    private let width: Double
    private var origins: MailOrigins?
    private var places: [MailThreadMenu.Destination] = []
    private var filled = ""
    private var drawn = 0
    private var chosen: (@MainActor () -> Void)?
    private var isComposing = false
    private var enter = EnterPress()
    var changed: @MainActor (_ isOpen: Bool) -> Void = { _ in }

    init(center: MailboxCenter, window: MailWindowState) {
        self.center = center
        self.window = window
        width = TextScale.shared.value.width(Double(DesignMailMetrics.moveWidth), holding: DesignParts.wordSize, atMost: 400)
            - 2 * Double(DesignMenuPanelMetrics.padding)
        content.width = width
        content.spacing = 4
        list.spacing = 1
        ListKeys.moveRows(in: list)
        scroller.content = list
        scroller.maxHeight = Self.longest
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        let rule = DesignParts.rule()
        rule.margin = DesignParts.sides(Self.side, 0)
        spam.spacing = 4
        spam.children.append(rule)
        for part in [field.view, scroller, spam] as [UIElement] { content.children.append(part) }
        flyout.placement = .bottom
        InterfaceFonts.shared.fill(flyout, with: content)
        listen()
    }

    var isOpen: Bool { flyout.isOpen }

    func show(at anchor: FrameworkElement, moving origins: MailOrigins, offersSpam: Bool = false) {
        guard !flyout.isOpen, !origins.keys.isEmpty else { return }
        self.origins = origins
        chosen = nil
        field.text = ""
        ConnectorSetupParts.show(spam, when: offersSpam)
        if spam.children.size < 2 {
            spam.children.append(row(MailParts.Glyph.spam, L10n.string("Report as spam"), detail: "") { [weak self] in
                guard let self, let keys = self.origins?.keys else { return }
                self.pick { $0.window.apply(.spam, to: keys, in: $0.center) }
            })
        }
        fill()
        try? flyout.showAt(anchor)
    }

    private func listen() {
        content.loaded.addHandler { sender, _ in
            guard let content = sender as? StackPanel else { return }
            DesignMenus.dress(above: content, corners: Double(DesignMenuPanelMetrics.radius),
                              padding: DesignParts.even(Double(DesignMenuPanelMetrics.padding)))
        }
        field.onChange = { [weak self] _ in self?.fill() }
        if let box = field.input as? TextBox {
            box.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
            box.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        }
        field.input.previewKeyDown.addHandler { [weak self] _, args in
            if let args { self?.take(args) }
        }
        list.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .up, let first = ListKeys.firstControl(in: self.list),
                  first.focusState != .unfocused else { return }
            args.handled = true
            WindowKeyboard.give(.keyboard, to: self.field.input)
        }
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.addNearEnd() }
        flyout.opened.addHandler { [weak self] _, _ in
            guard let self else { return }
            WindowKeyboard.give(.programmatic, to: self.field.input)
            self.changed(true)
        }
        flyout.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.closed() }
        }
    }

    private func take(_ args: KeyRoutedEventArgs) {
        guard !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return }
        switch args.key {
        case .down where !isComposing:
            guard let first = ListKeys.firstControl(in: list) ?? ListKeys.firstControl(in: spam) else { return }
            args.handled = true
            WindowKeyboard.give(.keyboard, to: first)
        case .enter:
            let isComposing = isComposing
            let acts = enter.acts(isHeld: args.keyStatus.wasKeyDown, isComposing: isComposing)
            args.handled = !isComposing
            guard acts else { return }
            if field.text != filled { fill() }
            if let first = places.first { move(to: first) }
        default: break
        }
    }

    private func fill() {
        filled = field.text
        places = origins.map { MailThreadMenu.destinations(of: $0, matching: filled, in: center) } ?? []
        drawn = 0
        list.children.clear()
        guard !places.isEmpty else {
            let words = L10n.string("No mailboxes found"), none = ComposerParts.label(words, size: DesignParts.captionSize, weight: 400)
            none.margin = DesignParts.even(Self.side)
            list.children.append(none)
            if flyout.isOpen { ScreenReader.say(words, from: field.input) }
            return
        }
        add()
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    private func add() {
        let next = PagedChoices.next(after: drawn, of: places.count)
        for place in places[next] {
            let glyph = place.folder.role == .label ? MailParts.Glyph.folder : MailParts.glyph(of: place.folder.role, all: false)
            list.children.append(row(glyph, place.folder.name, detail: place.parents.joined(separator: " › ")) { [weak self] in
                self?.move(to: place)
            })
        }
        drawn = next.upperBound
    }

    private func addNearEnd() {
        guard drawn < places.count,
              scroller.verticalOffset + scroller.viewportHeight + Self.near > list.actualHeight else { return }
        add()
    }

    private func row(_ glyph: String, _ title: String, detail: String, action: @escaping @MainActor () -> Void) -> Button {
        let line = Grid()
        line.columnSpacing = Self.signGap
        SidebarStyle.columns(line, [SidebarStyle.sign(Self.signRoom, size: DesignParts.wordSize), SidebarStyle.auto, SidebarStyle.star])
        let sign = DesignParts.sign(glyph, size: DesignParts.wordSize)
        sign.foreground = WindowsTheme.secondaryText.brush
        let name = ComposerParts.label(title, size: DesignParts.wordSize, color: WindowsTheme.text, weight: 400)
        name.maxWidth = max(40, width - 2 * Self.side - 2 * Self.signGap - Self.signRoom)
        let place = ComposerParts.label(detail, size: DesignParts.captionSize, weight: 400)
        for (column, part) in ([sign, name, place] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        let button = Button()
        ComposerParts.styleFlat(button, radius: Double(DesignMenuPanelMetrics.rowRadius) + 1)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = DesignParts.sides(Self.side, 0)
        button.minHeight = Self.row
        button.content = line
        let words = [title, detail].filter { !$0.isEmpty }.joined(separator: ", ")
        try? AutomationProperties.setName(button, words)
        try? ToolTipService.setToolTip(button, words)
        button.click.addHandler { _, _ in action() }
        return button
    }

    private func move(to place: MailThreadMenu.Destination) {
        guard let origins else { return }
        pick { $0.window.move(origins, to: place.place, in: $0.center) }
    }

    private func pick(_ action: @escaping @MainActor (MailMoveFlyout) -> Void) {
        guard flyout.isOpen, chosen == nil else { return }
        chosen = { [weak self] in if let self { action(self) } }
        try? flyout.hide()
    }

    private func closed() {
        guard !flyout.isOpen else { return }
        changed(false)
        let action = chosen
        chosen = nil
        origins = nil
        places = []
        drawn = 0
        list.children.clear()
        action?()
    }
}
