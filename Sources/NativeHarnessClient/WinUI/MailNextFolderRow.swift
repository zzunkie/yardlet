import Foundation
import UWP
import WinUI

@MainActor
final class MailNextFolderRow {
    struct State: Equatable {
        var glyph: String?
        var tint: Int?
        var title: String
        var shortTitle: String?
        var detail: String?
        var count = 0
        var level = 0
        var isOpen: Bool?
        var foldsApart = false
        var isChosen = false
        var star: Bool?

        var spoken: String {
            [title, detail, count > 0 ? L10n.format("%lld unread", count) : nil,
             isOpen.map { L10n.string($0 ? "Expanded" : "Collapsed") }].compactMap(\.self).joined(separator: ", ")
        }
    }

    struct Doors {
        var press: @MainActor () -> Void
        var fold: @MainActor () -> Void
        var star: @MainActor () -> Void
    }

    static let radius = Double(DesignMenuPanelMetrics.rowRadius)
    private static let titleShare = 0.65

    let view = Grid()
    let button = Button()
    private let doors: Doors
    private let face = Grid()
    private let sign = Border()
    private let title: MiddleLabel?
    private let words: TextBlock?
    private var detail: TextBlock?
    private var count: TextBlock?
    private var chevron: Button?
    private var star: Button?
    private var isHovering = false
    private var drawn: State?
    private var wholeWidth: Double?

    init(_ state: State, doors: Doors) {
        self.doors = doors
        if state.tint != nil {
            title = MiddleLabel("", size: SidebarStyle.labelFontSize, color: WindowsTheme.secondaryText, weight: 500, offersWhole: false)
            words = nil
        } else {
            title = nil
            let label = ComposerParts.label("", size: DesignParts.wordSize, color: WindowsTheme.text, weight: 400)
            WholeWords.wrap(label, lines: state.shortTitle == nil ? 2 : 1)
            words = label
        }
        view.cornerRadius = ConversationStyle.corners(Self.radius)
        view.background = SidebarStyle.clear
        view.minHeight = state.tint == nil ? Double(DesignMailMetrics.mailboxRow) : SidebarStyle.headerHeight
        SidebarStyle.columns(view, [SidebarStyle.star] + Array(repeating: SidebarStyle.auto, count: 3))
        ComposerParts.styleFlat(button, pointerOver: SidebarStyle.clear, radius: Self.radius)
        DesignParts.ring(around: button)
        button.focusVisualMargin = DesignParts.even(0)
        button.horizontalAlignment = .stretch
        button.verticalAlignment = .stretch
        try? Grid.setColumnSpan(button, 4)
        view.children.append(button)
        face.isHitTestVisible = false
        face.columnSpacing = 8
        SidebarStyle.columns(face, [SidebarStyle.sign(18, size: Double(DesignMailMetrics.mailboxIcon)), SidebarStyle.star, SidebarStyle.auto])
        sign.horizontalAlignment = .center
        sign.verticalAlignment = .center
        face.children.append(sign)
        let name: FrameworkElement = title?.view ?? words ?? sign
        try? Grid.setColumn(name, 1)
        if name !== sign { face.children.append(name) }
        view.children.append(face)
        try? AutomationProperties.setAccessibilityView(face, .raw)
        listen()
        show(state)
    }

    private func listen() {
        button.click.addHandler { [weak self] _, _ in self?.doors.press() }
        view.pointerEntered.addHandler { [weak self] _, _ in self?.hover(true) }
        view.pointerExited.addHandler { [weak self] _, _ in self?.hover(false) }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        view.gotFocus.addHandler { [weak self] _, _ in self?.showStar() }
        view.lostFocus.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.showStar() }
        }
    }

    private func hover(_ isOver: Bool) {
        isHovering = isOver
        showFill()
        showStar()
    }

    private func showFill() {
        view.background = isChosen ? WindowsTheme.selectedFill.brush
            : isHovering ? WindowsTheme.hoverFill.brush : SidebarStyle.clear
    }

    var hasKeyboard: Bool { KeptKeyboard(in: view) != nil }
    var isChosen: Bool { drawn?.isChosen == true }

    func show(_ state: State) {
        guard state != drawn else { return }
        let last = drawn
        drawn = state
        if last == nil || last?.glyph != state.glyph || last?.tint != state.tint {
            sign.child = state.tint.map { MailNextTint.dot($0) }
                ?? state.glyph.map {
                    ComposerParts.glyph($0, size: Double(DesignMailMetrics.mailboxIcon), color: WindowsTheme.text)
                }
        }
        if last?.title != state.title { showTitle(state) }
        showDetail(state.detail)
        showCount(state.count)
        showFill()
        showChevron(state.isOpen, name: state.title)
        let steps = Double(MailFolderIndent.steps(max(0, state.level - 1), upTo: MailFolderIndent.deepestInPanel))
        face.margin = DesignParts.sides(10 + steps * Double(DesignMailMetrics.mailboxStep), 4, 4)
        showStar()
        fit()
        try? ToolTipService.setToolTip(button, [state.title, state.detail].compactMap(\.self).joined(separator: "\n"))
        try? AutomationProperties.setName(button, state.spoken)
        try? AutomationProperties.setItemStatus(button, state.isChosen ? L10n.string("Selected") : "")
    }

    private func showTitle(_ state: State) {
        title?.show(state.title)
        guard let words else { return }
        WholeWords.show(state.title, in: words)
        guard state.shortTitle != nil else { return }
        try? words.measure(.init(width: .infinity, height: .infinity))
        wholeWidth = Double(words.desiredSize.width)
    }

    private func put(_ part: FrameworkElement, at column: Int32) {
        part.verticalAlignment = .center
        try? Grid.setColumn(part, column)
        view.children.append(part)
    }

    private func showDetail(_ text: String?) {
        if text != nil, detail == nil {
            let made = ComposerParts.label("", size: DesignParts.captionSize, weight: 400)
            try? Grid.setColumn(made, 2)
            face.children.append(made)
            detail = made
        }
        detail?.text = text ?? ""
        detail?.visibility = text == nil ? .collapsed : .visible
        face.columnDefinitions.getAt(1)?.width = text == nil ? SidebarStyle.star : SidebarStyle.auto
        face.columnDefinitions.getAt(2)?.width = text == nil ? SidebarStyle.auto : SidebarStyle.star
    }

    private func showCount(_ number: Int) {
        if number > 0, count == nil {
            let made = ConversationStyle.steady(ComposerParts.label("", size: DesignParts.captionSize, weight: 400))
            made.isHitTestVisible = false
            made.margin = DesignParts.sides(4, 0, 0)
            try? AutomationProperties.setAccessibilityView(made, .raw)
            put(made, at: 2)
            count = made
        }
        count?.text = number > 0 ? "\(number)" : ""
        count?.visibility = number > 0 ? .visible : .collapsed
    }

    private func showChevron(_ isOpen: Bool?, name: String) {
        view.padding = DesignParts.sides(0, 0, isOpen == nil ? 10 : 4, 0)
        button.margin = DesignParts.sides(0, 0, -view.padding.right, 0)
        guard let isOpen else {
            chevron?.visibility = .collapsed
            return
        }
        let chevron = chevron ?? small(size: 8, color: WindowsTheme.secondaryText) { [weak self] in
            guard let self else { return }
            if self.drawn?.foldsApart == true { self.doors.fold() } else { self.doors.press() }
        }
        if self.chevron == nil {
            chevron.isTabStop = false
            put(chevron, at: 3)
            self.chevron = chevron
        }
        chevron.visibility = .visible
        change(chevron, glyph: isOpen ? "\u{E70D}" : "\u{E76C}", name: L10n.string(isOpen ? "Collapse" : "Expand"), of: name)
    }

    private func showStar() {
        guard let state = drawn else { return }
        let hasKeyboard = [button, star].contains { ![nil, .unfocused, .pointer].contains($0?.focusState) }
        let isShown = state.star != nil && (isHovering || hasKeyboard)
        if isShown, star == nil {
            let made = small(size: 12, color: WindowsTheme.text) { [weak self] in self?.doors.star() }
            put(made, at: 1)
            star = made
        }
        star?.visibility = isShown ? .visible : .collapsed
        guard isShown, let star, let isOn = state.star else { return }
        change(star, glyph: isOn ? MailParts.Glyph.starred : MailParts.Glyph.star,
               name: L10n.string(isOn ? "Remove from favorites" : "Add to favorites"), of: state.title)
    }

    private func small(size: Double, color: ThemeColor, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, pointerOver: WindowsTheme.selectedFill.brush, radius: 7)
        button.padding = DesignParts.even(0)
        button.minWidth = 22
        button.minHeight = 24
        button.content = ComposerParts.glyph("", size: size, color: color)
        button.click.addHandler { _, _ in action() }
        return button
    }

    private func change(_ button: Button, glyph: String, name: String, of title: String) {
        let icon = button.content as? FontIcon
        guard icon?.glyph != glyph else { return }
        icon?.glyph = glyph
        try? ToolTipService.setToolTip(button, name)
        try? AutomationProperties.setName(button, "\(name), \(title)")
    }

    private func fit() {
        guard let words, let drawn, view.actualWidth > 0 else { return }
        let room = view.actualWidth - face.margin.left - 26
        if let short = drawn.shortTitle, let wholeWidth {
            WholeWords.show(wholeWidth > room - 26 ? short : drawn.title, in: words)
        }
        let widest = drawn.detail == nil ? .infinity : max(40, (room * Self.titleShare).rounded())
        if words.maxWidth != widest { words.maxWidth = widest }
    }
}
