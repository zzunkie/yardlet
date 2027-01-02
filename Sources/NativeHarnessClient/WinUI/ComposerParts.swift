import Foundation
import UWP
import WinUI

@MainActor
enum ComposerParts {
    static let clear = SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
    static let orange = ThemeColor(light: .rgb(1.00, 0.584, 0.00), dark: .rgb(1.00, 0.62, 0.04), design: \.warn)
    static let red = ThemeColor(light: .rgb(1.00, 0.23, 0.19), dark: .rgb(1.00, 0.27, 0.23), design: \.bad)
    static let white = ThemeColor(light: .gray(1), dark: .gray(1))
    static let ringTrack = ThemeColor(light: .ink(0.22), dark: .paper(0.22), design: \.fillHover)

    enum Glyph {
        static let plus = "\u{E710}"
        static let arrowUp = "\u{E74A}"
        static let arrowDown = "\u{E74B}"
        static let stop = "\u{E71A}"
        static let chevronDown = "\u{E70D}"
        static let shield = "\u{EA18}"
        static let warning = "\u{E7BA}"
        static let queue = "\u{E8FD}"
        static let steer = "\u{E72A}"
        static let clock = "\u{E823}"
        static let delivered = "\u{E930}"
        static let failed = "\u{E783}"
        static let retry = "\u{E72C}"
        static let edit = "\u{E70F}"
        static let remove = "\u{E711}"
        static let fromTask = "\u{E8BD}"
        static let plan = "\u{E9D5}"
        static let pause = "\u{E769}"
        static let play = "\u{E768}"
        static let attach = "\u{E723}"
        static let file = "\u{E8A5}"
        static let folder = "\u{E8B7}"
        static let place = "\u{E707}"
        static let skill = "\u{E945}"
        static let image = "\u{EB9F}"
    }

    static let controlHeight: Double = 24
    static let buttonSize: Double = 28

    static func corners(_ radius: Double) -> CornerRadius {
        CornerRadius(topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius)
    }

    static func glyph(_ code: String, size: Double = 12, color: ThemeColor = WindowsTheme.secondaryText) -> FontIcon {
        let icon = FontIcon()
        icon.glyph = code
        icon.fontSize = size
        icon.foreground = color.brush
        icon.verticalAlignment = .center
        return icon
    }

    static func label(_ words: String, size: Double = 13, color: ThemeColor = WindowsTheme.secondaryText,
                      weight: UInt16 = 500) -> TextBlock {
        let block = TextBlock()
        block.text = words
        block.fontSize = size
        block.fontWeight = UWP.FontWeight(weight: weight)
        block.foreground = color.brush
        block.textWrapping = .noWrap
        block.textTrimming = .characterEllipsis
        block.maxLines = 1
        block.verticalAlignment = .center
        return block
    }

    static func styleFlat(_ button: Button, rest: SolidColorBrush? = nil, pointerOver: SolidColorBrush? = nil,
                          pressed: SolidColorBrush? = nil, disabled: SolidColorBrush? = nil,
                          border: SolidColorBrush? = nil, radius: Double = 6) {
        let resources = button.resources
        func set(_ key: String, _ value: Any) { _ = resources?.insert(key, value) }
        let rest = rest ?? clear
        set("ButtonBackground", rest)
        set("ButtonBackgroundPointerOver", pointerOver ?? WindowsTheme.hoverFill.brush)
        set("ButtonBackgroundPressed", pressed ?? WindowsTheme.selectedFill.brush)
        set("ButtonBackgroundDisabled", disabled ?? rest)
        for state in ["", "PointerOver"] { set("ButtonBorderBrush\(state)", border ?? clear) }
        for state in ["Pressed", "Disabled"] { set("ButtonBorderBrush\(state)", clear) }
        button.background = rest
        let line: Double = border == nil ? 0 : 1
        if let border { button.borderBrush = border }
        button.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        button.cornerRadius = corners(radius)
        button.minWidth = 0
        button.minHeight = 0
    }

    static func styleBare(_ field: WinUI.Control) {
        let resources = field.resources
        func set(_ key: String, _ value: Any) { _ = resources?.insert(key, value) }
        for state in ["", "PointerOver", "Focused", "Disabled"] {
            set("TextControlBackground\(state)", clear)
            set("TextControlBorderBrush\(state)", clear)
            set("TextControlForeground\(state)", WindowsTheme.text.brush)
            set("TextControlPlaceholderForeground\(state)", WindowsTheme.tertiaryText.brush)
        }
        field.background = clear
        field.borderBrush = clear
        field.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        field.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        field.foreground = WindowsTheme.text.brush
    }

    @MainActor
    struct ControlLabel {
        let title: TextBlock
        let detail: TextBlock
        var detailMark = "· "
        var hasDetail: Bool { !detail.text.isEmpty }
        var titleLimit: Double { TextScale.shared.value.width(hasDetail ? 196 : 138, holding: 13) }

        func showDetail(_ words: String?) {
            detail.text = words.map { detailMark + $0 } ?? ""
            detail.visibility = hasDetail ? .visible : .collapsed
        }
    }

    static func control(title: String, detail: String? = nil, glyph code: String? = nil, chevron: Bool = false,
                        tint: ThemeColor = WindowsTheme.secondaryText, border: SolidColorBrush? = nil, name: String? = nil,
                        look: ComposerControlLook = .plain(.shown), icon: FrameworkElement? = nil,
                        chevronTint: ThemeColor? = nil,
                        onLabel: ((ControlLabel) -> Void)? = nil) -> Button {
        let button = Button()
        styleFlat(button, border: border, radius: look.radius)
        if look.isCapsule { DesignParts.keepRound(button, height: look.height) }
        SidebarStyle.least(look.height, of: button)
        button.padding = Thickness(left: look.side, top: 0, right: look.side, bottom: 0)
        button.verticalAlignment = .center
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = look.gap
        if let icon {
            icon.verticalAlignment = .center
            row.children.append(icon)
        }
        if let code { row.children.append(glyph(code, size: 11.5, color: tint)) }
        let words = label(title, color: tint)
        let controlLabel = ControlLabel(title: words, detail: label("", color: WindowsTheme.tertiaryText),
                                        detailMark: look.detailMark)
        controlLabel.showDetail(detail)
        controlLabel.detail.maxWidth = TextScale.shared.value.width(120, holding: 13)
        words.maxWidth = controlLabel.titleLimit
        row.children.append(words)
        row.children.append(controlLabel.detail)
        onLabel?(controlLabel)
        if chevron { row.children.append(glyph(Glyph.chevronDown, size: look.chevron, color: chevronTint ?? tint)) }
        button.content = row
        try? AutomationProperties.setName(button, name ?? title)
        showValue([title, detail].compactMap(\.self).joined(separator: ", "), of: button)
        return button
    }

    static func showValue(_ value: String, of control: Button) {
        let name = (try? AutomationProperties.getName(control)) ?? ""
        try? AutomationProperties.setItemStatus(control, value.isEmpty || name.contains(value) ? "" : value)
    }

    static func iconButton(_ code: String, name: String, size: Double = 12, foreground: ThemeColor,
                           fill: ThemeColor?, disabledFill: ThemeColor? = nil, radius: Double,
                           side: Double = buttonSize) -> Button {
        let button = Button()
        styleFlat(button, rest: fill?.brush, pointerOver: fill == nil ? nil : fill?.brush,
                  pressed: fill == nil ? nil : fill?.brush, disabled: disabledFill?.brush, radius: radius)
        button.minWidth = side
        button.minHeight = side
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.verticalAlignment = .center
        button.content = glyph(code, size: size, color: foreground)
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, name)
        return button
    }

    static func sendButton(name: String) -> Button {
        let look = ComposerLook.shown
        guard !look.isDesign else {
            let button = mainButton(Glyph.arrowUp, name: name, size: 13, side: 2 * look.sendRadius)
            button.isEnabled = false
            return button
        }
        let button = iconButton(Glyph.arrowUp, name: name, size: 13, foreground: WindowsTheme.primaryActionForeground,
                                fill: WindowsTheme.primaryActionFill,
                                disabledFill: WindowsTheme.subtleFill, radius: look.sendRadius)
        enableSend(button, false)
        return button
    }

    static func stopButton(name: String) -> Button {
        let look = ComposerLook.shown
        guard !look.isDesign else {
            let button = mainButton(Glyph.stop, name: name, size: look.stopGlyph, side: look.stopSide)
            button.margin = DesignParts.even(look.stopMargin)
            return button
        }
        return iconButton(Glyph.stop, name: name, size: look.stopGlyph, foreground: white, fill: red,
                          radius: look.stopSide / 2, side: look.stopSide)
    }

    private static func mainButton(_ code: String, name: String, size: Double, side: Double) -> Button {
        let button = DesignParts.iconButton(code, name: name, isProminent: true, side: side) {}
        (button.content as? FontIcon)?.fontSize = size
        button.verticalAlignment = .center
        return button
    }

    static func enableSend(_ button: Button, _ enabled: Bool, beside field: TextBox? = nil) {
        guard button.isEnabled != enabled else { return }
        if !enabled, button.focusState != .unfocused, let field { WindowKeyboard.give(to: field) }
        button.isEnabled = enabled
        guard !ComposerLook.shown.isDesign else { return }
        (button.content as? FontIcon)?.foreground = (enabled ? WindowsTheme.primaryActionForeground
            : WindowsTheme.tertiaryText).brush
    }

    static func enableStop(_ button: Button, _ enabled: Bool, beside field: TextBox) {
        guard button.isEnabled != enabled else { return }
        if !enabled, button.focusState != .unfocused { WindowKeyboard.give(to: field) }
        button.isEnabled = enabled
        if !ComposerLook.shown.isDesign { button.opacity = enabled ? 1 : 0.5 }
    }

    static func name(_ button: Button, _ title: String, sending keys: SendShortcut) {
        try? ToolTipService.setToolTip(button, help(title, sending: keys))
    }

    nonisolated static func help(_ title: String, sending keys: SendShortcut) -> String {
        keys.sendSymbol.isEmpty ? title : "\(title) (\(keys.sendSymbol))"
    }

    static func severityColor(_ severity: ComposerContextSummary.Severity) -> ThemeColor {
        switch severity {
        case .normal: WindowsTheme.secondaryText
        case .warning: orange
        case .critical: red
        }
    }

    static func menuItem(_ title: String, glyph code: String? = nil, keys: String? = nil,
                         action: @escaping @MainActor () -> Void) -> MenuFlyoutItem {
        let item = MenuFlyoutItem()
        item.text = title
        if let code {
            let icon = FontIcon()
            icon.glyph = code
            item.icon = icon
        }
        if let keys { item.keyboardAcceleratorTextOverride = keys }
        item.click.addHandler { _, _ in action() }
        return item
    }
}

@MainActor
final class ComposerCard {
    let view = Grid()
    let field = TextBox()
    let top = StackPanel()
    private let chips = Border()
    let suggestions = StackPanel()
    var leading: StackPanel { footer.leading }
    var trailing: StackPanel { footer.trailing }
    var text: String { YardletInstructionsSettings.normalizedNewlines(field.text) }
    let extras = StackPanel()
    let drop: ComposerDrop
    private let notice = TextBlock()
    private let noticePanel = StackPanel()
    private let reportButton = HyperlinkButton()
    private let publicReportButton = HyperlinkButton()
    private var report: PrivateFeedbackContext?
    private var reportPublicly: (@MainActor () -> Void)?
    private let limitPanel = StackPanel()
    private let limitWords = ConversationStyle.prose("", size: ConversationStyle.captionSize)
    private let limitButtons = WrappingRow(spacing: NewDesign.shows(.composer) ? 8 : 14)
    private var limitLine: LimitLine?
    private var limitEnd: Task<Void, Never>?
    private var limitActions: (continueElsewhere: (@MainActor () -> Void)?, switchAccount: (@MainActor () -> Void)?,
                               send: (@MainActor () -> Void)?) = (nil, nil, nil)
    private static let haloWidth: Double = 2.5
    private let shadow = CardShadow(cornerRadius: WindowsTheme.composerCornerRadius, fill: WindowsTheme.input)
    private let halo = Border()
    private let frame = Border()
    private let grid = Grid()
    private let footer = ComposerFooter()
    private var modelLabel: ComposerParts.ControlLabel?
    private let metrics: Metrics
    private let look = ComposerLook.shown
    private var waitHint: ComposerWaitHint?
    private var saidWait: String?
    private let shellBadge = Border()
    private(set) var isShellMode = false
    var prompt: ComposerPrompt?
    private static let shellFontSize: Double = 13
    var emphasis = Emphasis.alone {
        didSet { if emphasis != oldValue { showFocus(field.focusState != .unfocused) } }
    }

    enum Emphasis { case alone, focused, unfocused }

    private struct LimitLine: Equatable {
        let words: String
        let offersAccount: Bool
        let goesElsewhere: Bool
    }

    @MainActor struct Metrics {
        var chipsTop: Double
        var text: Thickness
        var minTextHeight: Double
        var lineLimit: Int
        var fontSize: Double

        static let task = Metrics(chipsTop: 9, text: Thickness(left: 15, top: 12, right: 15, bottom: 6),
                                  minTextHeight: 40, lineLimit: 8, fontSize: WindowsTheme.bodyFontSize)
        static let newTask = Metrics(chipsTop: 10, text: Thickness(left: 16, top: 16, right: 16, bottom: 12),
                                     minTextHeight: 2 * ConversationStyle.lineHeight(WindowsTheme.bodyFontSize),
                                     lineLimit: 10, fontSize: WindowsTheme.bodyFontSize)
    }

    init(metrics: Metrics) {
        self.metrics = metrics
        drop = ComposerDrop(on: view)
        let composing = DroppedWords.Composing(of: field)
        drop.words = ({ [weak field] in field }, { [weak field] in composing.put(in: field) })
        view.children.append(shadow.view)
        halo.isHitTestVisible = false
        halo.margin = Thickness(left: -Self.haloWidth, top: -Self.haloWidth, right: -Self.haloWidth, bottom: -Self.haloWidth)
        halo.borderThickness = Thickness(left: Self.haloWidth, top: Self.haloWidth, right: Self.haloWidth,
                                         bottom: Self.haloWidth)
        halo.cornerRadius = ComposerParts.corners(WindowsTheme.composerCornerRadius + Self.haloWidth)
        halo.borderBrush = WindowsTheme.composerFocusHalo.brush
        halo.visibility = .collapsed
        view.children.append(halo)
        frame.cornerRadius = ComposerParts.corners(WindowsTheme.composerCornerRadius)
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.children.append(frame)
        drop.place(in: view)
        showFocus(false)

        for _ in 0..<9 {
            let row = RowDefinition()
            row.height = GridLength(value: 0, gridUnitType: .auto)
            grid.rowDefinitions.append(row)
        }
        limitPanel.spacing = 6
        limitPanel.margin = Thickness(left: 16, top: 12, right: 16, bottom: 0)
        limitPanel.visibility = .collapsed
        limitButtons.view.spacing = 6
        limitPanel.children.append(limitWords)
        limitPanel.children.append(limitButtons.view)
        grid.children.append(limitPanel)

        top.spacing = 4
        top.margin = Thickness(left: 10, top: 8, right: 10, bottom: 0)
        top.visibility = .collapsed
        try? Grid.setRow(top, 2)
        grid.children.append(top)

        try? Grid.setRow(chips, 3)
        grid.children.append(chips)

        try? Grid.setRow(suggestions, 4)
        grid.children.append(suggestions)

        styleField(metrics)
        try? Grid.setRow(field, 5)
        grid.children.append(field)
        makeShellBadge()

        notice.textWrapping = .wrap
        notice.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: notice)
        WholeWords.offerCopy(on: notice, changes: true)
        notice.fontSize = 12
        notice.foreground = ComposerParts.orange.brush
        noticePanel.margin = Thickness(left: metrics.text.left, top: 0, right: metrics.text.right, bottom: 8)
        noticePanel.visibility = .collapsed
        noticePanel.spacing = 4
        noticePanel.children.append(notice)
        for (button, title) in [(reportButton, "Send problem report"), (publicReportButton, "Report a Problem…")] {
            button.content = L10n.string(title)
            button.fontSize = 12
            button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        }
        HoverHint.show(L10n.string("Tell the Yardlet team privately what happened"), on: reportButton)
        reportButton.click.addHandler { [weak self] _, _ in
            if let self, let report = self.report { FeedbackDialog.open(report, from: self.view) }
        }
        publicReportButton.click.addHandler { [weak self] _, _ in self?.reportPublicly?() }
        noticePanel.children.append(ConversationStyle.row([reportButton, publicReportButton], spacing: 14))
        try? Grid.setRow(noticePanel, 6)
        grid.children.append(noticePanel)

        extras.margin = Thickness(left: metrics.text.left, top: 0, right: metrics.text.right, bottom: 0)
        try? Grid.setRow(extras, 7)
        grid.children.append(extras)

        try? Grid.setRow(footer.view, 8)
        grid.children.append(footer.view)
        view.sizeChanged.addHandler { [weak self] _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            self?.fitFooter()
        }
        grid.margin = Thickness(left: -1, top: -1, right: -1, bottom: -1)
        frame.child = grid

        field.loaded.addHandler { [weak self] _, _ in self?.cutSuggestion() }
        field.gotFocus.addHandler { [weak self] _, _ in self?.showFocus(true) }
        field.lostFocus.addHandler { [weak self] _, _ in self?.showFocus(false) }
    }

    func place(chips row: FrameworkElement) {
        row.margin = Thickness(left: 14, top: metrics.chipsTop, right: 14, bottom: 0)
        chips.child = row
    }

    private func makeShellBadge() {
        let words = ComposerParts.label("PowerShell", size: 11, weight: 600)
        words.foreground = WindowsTheme.accentText.brush
        shellBadge.child = words
        shellBadge.background = WindowsTheme.dropFill.brush
        shellBadge.cornerRadius = ComposerParts.corners(9)
        shellBadge.padding = Thickness(left: 7, top: 1, right: 7, bottom: 2)
        shellBadge.margin = metrics.text
        shellBadge.horizontalAlignment = .left
        shellBadge.verticalAlignment = .top
        shellBadge.visibility = .collapsed
        try? ToolTipService.setToolTip(shellBadge, L10n.string("Run as a shell command"))
        try? Grid.setRow(shellBadge, 5)
        grid.children.append(shellBadge)
    }

    func put(_ text: String, selecting remembered: Range<String.Index>? = nil, isSameDraft: Bool = false) {
        if isSameDraft, Self.adds(text, to: self.text) { return Self.type(text, in: field) }
        if self.text != text { field.text = text }
        let range = Self.selection(in: text, remembered: remembered)
        try? field.select(Int32(range.location), Int32(range.length))
    }

    func forgetSteps() {
        drop.turn += 1
        try? field.clearUndoRedoHistory()
    }

    func rememberSelection(in draft: some ComposerDraftEditing) {
        draft.rememberSelection(NSRange(location: Int(field.selectionStart), length: Int(field.selectionLength)), in: text)
    }

    func settle(_ draft: String, after shared: String?) -> String {
        let text = Self.settled(box: self.text, shared: shared, draft: draft)
        if self.text != text { put(text, isSameDraft: true) }
        return text
    }

    nonisolated static func settled(box: String, shared: String?, draft: String) -> String {
        guard let shared, box != shared else { return draft }
        return box
    }

    nonisolated static func adds(_ text: String, to typed: String) -> Bool {
        text != typed && text.hasPrefix(typed)
    }

    nonisolated static func selection(in text: String, remembered: Range<String.Index>?) -> NSRange {
        remembered.map { NSRange($0, in: text) } ?? NSRange(location: text.utf16.count, length: 0)
    }

    func show(isShellMode: Bool) {
        guard isShellMode != self.isShellMode else { return }
        self.isShellMode = isShellMode
        shellBadge.visibility = isShellMode ? .visible : .collapsed
        var margin = metrics.text
        if isShellMode {
            field.fontFamily = ConversationStyle.codeFont()
            try? shellBadge.measure(.init(width: .infinity, height: .infinity))
            margin.left = Double(shellBadge.desiredSize.width).rounded(.up) - metrics.text.right + 7
        } else {
            try? field.clearValue(WinUI.Control.fontFamilyProperty)
        }
        field.margin = margin
        field.fontSize = isShellMode ? Self.shellFontSize : metrics.fontSize
        showFocus(field.focusState != .unfocused)
    }

    private func showFocus(_ isFocused: Bool) {
        guard !look.isDesign else {
            frame.background = WindowsTheme.input.brush
            frame.borderBrush = (isShellMode ? WindowsTheme.accent
                                 : isFocused ? WindowsTheme.composerFocusEdge : WindowsTheme.edge).brush
            shadow.look = .composer(isInFront: emphasis != .unfocused)
            return
        }
        let isFlat = emphasis == .unfocused, isInUse = emphasis == .focused
        frame.background = (isFlat ? WindowsTheme.blockShade : WindowsTheme.input).brush
        frame.borderBrush = (isShellMode ? WindowsTheme.accent
                             : isFocused ? WindowsTheme.composerFocusBorder
                             : isInUse ? WindowsTheme.strongSeparator : WindowsTheme.separator).brush
        shadow.isRaised = isFocused || isInUse
        shadow.view.opacity = isFlat ? 0 : 1
        halo.visibility = isFocused && !isShellMode ? .visible : .collapsed
    }

    private var controls: [Control] {
        [leading, trailing].flatMap { $0.children.compactMap { $0 as? Control } }
    }

    private static func key(_ control: Control) -> String {
        String(((try? AutomationProperties.getName(control)) ?? "").prefix { $0 != "," })
    }

    var heldControl: String? { controls.first { $0.focusState != .unfocused }.map(Self.key) }

    func giveKeyboard(to held: String?) {
        guard let held, !WindowKeyboard.waits(for: field, { [weak self] in self?.giveKeyboard(to: held) }) else { return }
        let same = controls.first { Self.key($0) == held && $0.visibility == .visible && $0.isEnabled }
        for control in [same, field].compactMap({ $0 }) {
            try? control.updateLayout()
            if (try? control.focus(.programmatic)) == true { return }
        }
    }

    func fitTaskControls(modelLabel: ComposerParts.ControlLabel?) {
        self.modelLabel = modelLabel
        fitFooter()
    }

    func fitFooter() {
        footer.fit(width: view.actualWidth - frame.borderThickness.left - frame.borderThickness.right
            - footer.view.margin.left - footer.view.margin.right, model: modelLabel)
    }

    private func styleField(_ metrics: Metrics) {
        ComposerParts.styleBare(field)
        field.margin = metrics.text
        field.minHeight = metrics.minTextHeight
        field.maxHeight = Double(metrics.lineLimit) * ConversationStyle.lineHeight(metrics.fontSize)
        field.fontSize = metrics.fontSize
        field.placeholderForeground = WindowsTheme.tertiaryText.brush
        field.isSpellCheckEnabled = false
    }

    func place(belowLimit view: FrameworkElement) {
        let both = StackPanel()
        var index: UInt32 = 0
        guard grid.children.indexOf(limitPanel, &index) else { return }
        grid.children.removeAt(index)
        both.children.append(limitPanel)
        both.children.append(view)
        grid.children.insertAt(index, both)
    }

    func showLimit(_ limit: PlanLimit?, continueElsewhere: (@MainActor () -> Void)? = nil,
                   switchAccount: (@MainActor () -> Void)? = nil, send: (@MainActor () -> Void)? = nil) {
        limitActions = (continueElsewhere, switchAccount, send)
        let next = send == nil ? nil : limit.map {
            LimitLine(words: $0.message + " " + $0.warning, offersAccount: switchAccount != nil,
                      goesElsewhere: continueElsewhere != nil)
        }
        guard next != limitLine else { return }
        limitLine = next
        limitPanel.visibility = next == nil ? .collapsed : .visible
        limitEnd?.cancel()
        limitEnd = nil
        guard let next else { return }
        limitEnd = limit?.resetsAt.map(hideLimit)
        WholeWords.show(next.words, in: limitWords)
        say(next.words)
        let elsewhereTitle = L10n.string("Continue with another AI")
        let elsewhere = next.goesElsewhere ? Self.limitButton(elsewhereTitle) { [weak self] in
            self?.limitActions.continueElsewhere?()
        } : nil
        let account = next.offersAccount ? Self.limitButton(L10n.string("Switch account")) { [weak self] in
            self?.limitActions.switchAccount?()
        } : nil
        let sendAnyway = Self.limitButton(L10n.string("Send anyway")) { [weak self] in self?.limitActions.send?() }
        limitButtons.fill([elsewhere, account, sendAnyway].compactMap { $0 })
    }

    private static func limitButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        NewDesign.shows(.composer) ? DesignParts.button(title, size: .small, action: action)
            : ConversationStyle.grayButton(title, action: action)
    }

    private func hideLimit(at end: Date) -> Task<Void, Never> {
        Task { [weak self] in
            await UsageLimitAutoContinue.wait(until: end)
            guard !Task.isCancelled else { return }
            self?.showLimit(nil)
        }
    }

    func showWait(_ next: ComposerWaitWords?, isWaiting: Bool) {
        if !isWaiting { saidWait = nil }
        guard next != nil || waitHint != nil else { return }
        let hint = waitHint ?? makeWaitHint()
        hint.show(next)
        guard let words = next?.words, words != saidWait else { return }
        saidWait = words
        say(words)
    }

    private func makeWaitHint() -> ComposerWaitHint {
        let hint = ComposerWaitHint()
        waitHint = hint
        try? Grid.setRow(hint.view, 1)
        grid.children.append(hint.view)
        return hint
    }

    func showNotice(_ text: String?, report: PrivateFeedbackContext? = nil, reportPublicly: (@MainActor () -> Void)? = nil) {
        let text = text ?? "", isNew = text != WholeWords.plain(notice.text)
        WholeWords.show(text, in: notice)
        self.report = report
        self.reportPublicly = reportPublicly
        reportButton.visibility = report == nil ? .collapsed : .visible
        publicReportButton.visibility = reportPublicly == nil ? .collapsed : .visible
        noticePanel.visibility = text.isEmpty ? .collapsed : .visible
        if isNew { say(text) }
    }

    private func say(_ words: String) {
        guard field.focusState != .unfocused || heldControl != nil, ScreenReader.isInFront(field) else { return }
        ScreenReader.say(words, from: field, about: .conversation)
    }

    func placed(top: Double = ComposerLook.spaceAbove, bottom: Double = 16) -> FrameworkElement {
        view.maxWidth = WindowsTheme.conversationColumnWidth
        view.horizontalAlignment = .stretch
        let frame = Grid()
        frame.padding = Thickness(left: WindowsTheme.conversationInset, top: top, right: WindowsTheme.conversationInset,
                                  bottom: bottom)
        frame.children.append(view)
        return frame
    }
}
