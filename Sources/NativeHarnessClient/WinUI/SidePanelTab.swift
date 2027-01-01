import Foundation
import UWP
import WinUI

@MainActor
final class SidePanelTabView {
    enum Part: CaseIterable { case title, mute, close }

    let id: String
    let view = Grid()
    var perform: @MainActor (SidePanelStrip.Action) -> Void = { _ in }
    var fill: @MainActor (MenuFlyout) -> Void = { _ in }
    var onWidth: @MainActor () -> Void = {}
    private(set) var naturalWidth: Double = 0
    private let kind: SidePanelStrip.Kind
    private let look = SidePanelStripLook.shown
    private let button = Button()
    private let mute: Button
    private let close: Button
    private let icon = Border()
    private let marked = Grid()
    private let title = MiddleLabel(weight: 400, offersWhole: false)
    private let waits = SidePanelTabMark.dot()
    private let agent = SidePanelTabMark.sparkles()
    private let menu = MenuFlyout()
    private var drawn: SidePanelStrip.Item?
    private var isTitled = true
    private var titleWidth: Double = 0
    private var settledTitle: Double?
    private var partsWidth: Double = 0
    private lazy var loading = LateSign(after: .milliseconds(500)) { [weak self] _ in self?.drawMark() }
    private lazy var longLoad = LateSign(after: .milliseconds(1_500)) { [weak self] isLong in
        guard isLong, let self, let drawn = self.drawn else { return }
        self.measure(drawn)
        self.onWidth()
    }
    private var roomForTitle = Double.infinity
    private var isUnderPointer = false
    private var hasKeyboard = false
    private static let line: Double = 1
    private static var iconSize: Double { TextScale.shared.value.room(16, holding: 12) }
    private static var smallButton: Double { TextScale.shared.value.room(20, holding: 11) }
    private static let end: Double = 3
    private static let pixelRounding: Double = 2
    private nonisolated static let leastTitle: Double = 20

    init(_ id: String, kind: SidePanelStrip.Kind) {
        self.id = id
        self.kind = kind
        close = Self.button("\u{E711}", L10n.string("Close tab"), size: 9)
        mute = Self.button("\u{E767}", L10n.string("Mute Tab"), size: 11)
        view.minHeight = look.tabHeight
        view.cornerRadius = ComposerParts.corners(look.tabRadius)
        if look.isDesign {
            view.sizeChanged.addHandler { [weak self] _, change in
                guard let change, change.newSize.height != change.previousSize.height else { return }
                self?.view.cornerRadius = ComposerParts.corners(Double(change.newSize.height) / 2)
            }
        }
        view.borderThickness = Thickness(left: Self.line, top: Self.line, right: Self.line, bottom: Self.line)
        let words = Grid()
        words.columnSpacing = look.tabGap
        SidebarStyle.columns(words, [SidebarStyle.auto, SidebarStyle.star])
        SidebarStyle.leastSquare(16, of: icon)
        fitSigns()
        marked.margin = Thickness(left: -4, top: -4, right: -4, bottom: -4)
        for part in [icon, waits, agent] as [FrameworkElement] { marked.children.append(part) }
        for (column, part) in ([marked, title.view] as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            words.children.append(part)
        }
        ComposerParts.styleFlat(button, pointerOver: SidebarStyle.clear, pressed: SidebarStyle.clear)
        button.horizontalAlignment = .stretch
        button.verticalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.content = words
        button.click.addHandler { [weak self] _, _ in self?.perform(.show) }
        view.children.append(button)
        mute.visibility = .collapsed
        mute.click.addHandler { [weak self] _, _ in
            guard let self, let item = self.drawn, let page = item.page else { return }
            self.perform(.page(.mute(item.tab.audio != .muted), page.key))
        }
        view.children.append(mute)
        close.margin = Thickness(left: 0, top: 0, right: Self.end, bottom: 0)
        close.click.addHandler { [weak self] _, _ in self?.perform(.close) }
        view.children.append(close)
        menu.opening.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.fill(self.menu)
        }
        view.contextFlyout = menu
        followPointerAndKeyboard()
    }

    var handle: ButtonBase { button }

    private func fitSigns() {
        SidebarStyle.leastSquare(Self.iconSize + 8, of: marked)
        for button in [mute, close] {
            button.minWidth = Self.smallButton
            button.minHeight = Self.smallButton
        }
        SidePanelTabMark.fitSparkles(agent)
    }

    func focus() {
        _ = try? button.focus(.programmatic)
    }

    private func button(_ part: Part) -> Button {
        switch part {
        case .title: button
        case .mute: mute
        case .close: close
        }
    }

    var held: (part: Part, state: FocusState)? {
        Part.allCases.lazy.map { ($0, self.button($0).focusState) }.first { $0.1 != .unfocused }
    }

    func focus(_ part: Part, _ state: FocusState) {
        let wanted = button(part), takes = wanted.isEnabled && wanted.visibility == .visible
        let next = takes ? wanted : button
        guard next.focusState == .unfocused else { return }
        try? next.updateLayout()
        next.focusInPlace(state)
        if !takes { next.leaveOutQuickPress() }
    }

    func takeOver(_ state: FocusState) {
        focus(.title, state)
        button.leaveOutQuickPress()
    }

    func show(_ item: SidePanelStrip.Item) {
        guard item != drawn else { return }
        let before = drawn
        drawn = item
        let tab = item.tab
        title.show(tab.title)
        title.weight = item.isShown ? look.shownWeight : 400
        title.foreground = (item.isShown ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        close.isEnabled = tab.isClosable
        loading.show(tab.isLoading)
        longLoad.show(tab.isLoading)
        if before == nil || !tab.isLoading && before.map({ Self.looks($0.tab) != Self.looks(tab) }) == true { drawMark() }
        if before?.tab.audio != tab.audio || before?.tab.title != tab.title { drawMute(tab) }
        waits.visibility = tab.waitNote == nil ? .collapsed : .visible
        agent.visibility = tab.isAgentUsing ? .visible : .collapsed
        let states = [tab.waitNote ?? "", tab.isAgentUsing ? L10n.string("The agent is using this tab") : ""]
        try? AutomationProperties.setName(button, tab.title)
        try? AutomationProperties.setItemStatus(button, Self.lines([item.isShown ? L10n.string("Selected") : ""] + states, ", "))
        try? AutomationProperties.setName(close, kind.closeName(tab.title))
        HoverHint.show(Self.lines([tab.title, tab.detail ?? item.page?.address ?? ""] + states, "\n"), on: button)
        measure(item)
    }

    func fitWords() {
        fitSigns()
        settledTitle = nil
        if let drawn { measure(drawn) }
    }

    private func measure(_ item: SidePanelStrip.Item) {
        title.view.visibility = .visible
        titleWidth = HomeRows.width(title.view).rounded(.up)
        if !item.tab.isLoading || longLoad.isShown { settledTitle = titleWidth }
        partsWidth = 2 * Self.line + look.tabSide + Self.iconSize + look.tabGap + trailing(offersClose: item.isShown)
            + Self.pixelRounding
        naturalWidth = partsWidth + max(settledTitle ?? titleWidth, min(titleWidth, Self.leastTitle))
        layOut()
    }

    private func drawMark() {
        if let tab = drawn?.tab { icon.child = Self.mark(tab, isLoading: loading.isShown) }
    }

    func fit(_ width: Double) {
        view.width = width
        isTitled = width >= min(Double(PanelTabMetrics.titledWidth), naturalWidth) - 0.5
        roomForTitle = width - partsWidth
        layOut()
    }

    private func followPointerAndKeyboard() {
        view.pointerEntered.addHandler { [weak self] _, args in
            guard let self, args?.pointer?.pointerDeviceType != .touch else { return }
            self.isUnderPointer = true
            self.layOut()
        }
        for left in [view.pointerExited, view.pointerCanceled] {
            left.addHandler { [weak self] _, _ in self?.pointerLeft() }
        }
        view.unloaded.addHandler { [weak self] _, _ in self?.pointerLeft() }
        view.gotFocus.addHandler { [weak self] _, _ in
            self?.hasKeyboard = true
            self?.layOut()
        }
        view.lostFocus.addHandler { [weak self] _, _ in
            self?.hasKeyboard = false
            self?.layOut()
        }
        view.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let tab = sender as? UIElement, let point = try? args.getCurrentPoint(tab),
                  point.properties.isMiddleButtonPressed else { return }
            args.handled = true
            self.perform(.close)
        }
    }

    private func pointerLeft() {
        guard isUnderPointer else { return }
        isUnderPointer = false
        layOut()
    }

    private func layOut() {
        guard let item = drawn else { return }
        let offersClose = isTitled && (item.isShown || isUnderPointer || hasKeyboard)
        view.background = item.isShown ? WindowsTheme.raisedTab.brush
            : isUnderPointer ? WindowsTheme.hoverFill.brush : SidebarStyle.clear
        let rim = look.isDesign ? DesignPartColors.plateLine : WindowsTheme.separator
        view.borderBrush = item.isShown ? rim.brush : SidebarStyle.clear
        title.view.visibility = isTitled && Self.holds(titleWidth, in: roomForTitle) ? .visible : .collapsed
        close.visibility = isTitled ? .visible : .collapsed
        close.opacity = offersClose ? 1 : 0
        close.isHitTestVisible = offersClose
        mute.visibility = isTitled && canMute ? .visible : .collapsed
        mute.margin = Thickness(left: 0, top: 0, right: Self.end + (offersClose ? Self.smallButton : 0), bottom: 0)
        button.padding = isTitled
            ? Thickness(left: look.tabSide, top: 0, right: trailing(offersClose: offersClose), bottom: 0)
            : Thickness(left: (Double(PanelTabMetrics.markWidth) - Self.iconSize) / 2 - Self.line, top: 0, right: 0, bottom: 0)
    }

    nonisolated static func holds(_ title: Double, in room: Double) -> Bool { room + 0.5 >= min(title, leastTitle) }

    private func trailing(offersClose: Bool) -> Double {
        let buttons = (offersClose ? Self.smallButton : 0) + (canMute ? Self.smallButton : 0)
        guard buttons > 0 else { return look.tabSide }
        return Self.end + buttons + (offersClose && drawn?.isShown == false ? 2 : look.tabGap)
    }

    private var canMute: Bool { drawn?.tab.audio != nil && drawn?.page?.isOpen == true }

    private func drawMute(_ tab: WorkSurfaceTab) {
        let isMuted = tab.audio == .muted
        (mute.content as? FontIcon)?.glyph = isMuted ? "\u{E74F}" : "\u{E767}"
        try? AutomationProperties.setName(mute, L10n.format(isMuted ? "Unmute tab %@" : "Mute tab %@", tab.title))
        try? ToolTipService.setToolTip(mute, L10n.string(isMuted ? "Unmute Tab" : "Mute Tab"))
    }

    private static func button(_ glyph: String, _ name: String, size: Double) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: size, foreground: WindowsTheme.secondaryText, fill: nil,
                                              radius: smallButton / 2, side: smallButton)
        button.horizontalAlignment = .right
        return button
    }

    private static func lines(_ texts: [String], _ separator: String) -> String {
        texts.filter { !$0.isEmpty }.joined(separator: separator)
    }

    private struct Looks: Equatable {
        var isLoading: Bool, isDiscarded: Bool
        var harness: HarnessKind?
        var favicon: Data?
        var symbol: String
    }

    private static func looks(_ tab: WorkSurfaceTab) -> Looks {
        Looks(isLoading: tab.isLoading, isDiscarded: tab.isDiscarded, harness: tab.harness, favicon: tab.favicon,
              symbol: tab.systemName)
    }

    private static func mark(_ tab: WorkSurfaceTab, isLoading: Bool) -> UIElement {
        if isLoading { return ConversationStyle.spinner(size: 12) }
        guard tab.isDiscarded else { return SidePanelTabGlyphs.element(for: tab) }
        let ring = Ellipse(), dash = DoubleCollection(), mark = Grid()
        for length in [2, 1.5] { dash.append(length) }
        ring.stroke = WindowsTheme.tertiaryText.brush
        ring.strokeThickness = 1
        ring.strokeDashArray = dash
        let small = SidePanelTabGlyphs.element(for: tab, isSmall: true)
        small.opacity = 0.6
        for part in [ring, small] as [FrameworkElement] { mark.children.append(part) }
        return mark
    }
}

@MainActor
private enum SidePanelTabMark {
    static func dot() -> FrameworkElement {
        let dot = Ellipse()
        dot.fill = ComposerParts.orange.brush
        return ringed(dot, size: 7, at: .top)
    }

    static func sparkles() -> Border {
        let mark = ComposerParts.glyph("\u{E945}", size: 8, color: WindowsTheme.accent)
        return ringed(mark, size: 9, at: .bottom)
    }

    static func fitSparkles(_ ring: Border) { fit(ring, size: TextScale.shared.value.room(9, holding: 8)) }

    private static func fit(_ ring: Border, size: Double) {
        ring.width = size + 3
        ring.height = size + 3
        ring.cornerRadius = ComposerParts.corners((size + 3) / 2)
    }

    private static func ringed(_ mark: FrameworkElement, size: Double, at edge: VerticalAlignment) -> Border {
        let ring = Border()
        fit(ring, size: size)
        ring.background = WindowsTheme.canvasShade.brush
        ring.padding = Thickness(left: 1.5, top: 1.5, right: 1.5, bottom: 1.5)
        ring.horizontalAlignment = .right
        ring.verticalAlignment = edge
        ring.isHitTestVisible = false
        ring.visibility = .collapsed
        ring.child = mark
        return ring
    }
}

@MainActor
enum SidePanelTabGlyphs {
    static let panel = "\u{E90D}"

    static func element(for tab: WorkSurfaceTab, isSmall: Bool = false) -> FrameworkElement {
        let mark = mark(for: tab, isSmall: isSmall)
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        return mark
    }

    private static func mark(for tab: WorkSurfaceTab, isSmall: Bool) -> FrameworkElement {
        if let harness = tab.harness, let icon = HarnessIcon.element(for: harness, size: isSmall ? 10 : 14) { return icon }
        if let favicon = tab.favicon, !favicon.isEmpty { return PackagedImage.element(favicon, size: isSmall ? 10 : 16) }
        let code = TaskSurfaceNavigationProjection.filePath(inTab: tab.id).map { RailCards.glyph(URL(filePath: $0)) }
            ?? glyph(tab.systemName)
        return ComposerParts.glyph(code, size: isSmall ? 8 : 12)
    }

    static func glyph(_ systemName: String) -> String {
        switch systemName {
        case "plus.rectangle": "\u{E8A5}"
        case "globe": "\u{E774}"
        case "terminal": "\u{E756}"
        case "plus": "\u{E710}"
        default: CommandPaletteGlyphs.glyph(systemName)
        }
    }
}
