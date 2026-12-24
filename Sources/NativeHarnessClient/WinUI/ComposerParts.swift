import Foundation
import UWP
import WinUI

@MainActor
enum ComposerParts {
    static let clear = SolidColorBrush(UWP.Color(a: 0, r: 0, g: 0, b: 0))
    static let orange = ThemeColor(light: .rgb(1.00, 0.584, 0.00), dark: .rgb(1.00, 0.62, 0.04))
    static let red = ThemeColor(light: .rgb(1.00, 0.23, 0.19), dark: .rgb(1.00, 0.27, 0.23))
    static let white = ThemeColor(light: .gray(1), dark: .gray(1))
    static let ringTrack = ThemeColor(light: .ink(0.22), dark: .paper(0.22))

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

    struct ControlLabel {
        let title: TextBlock
        let detail: TextBlock?
        var titleLimit: Double { detail == nil ? 138 : 196 }
    }

    static func control(title: String, detail: String? = nil, glyph code: String? = nil, chevron: Bool = false,
                        tint: ThemeColor = WindowsTheme.secondaryText, border: SolidColorBrush? = nil, name: String? = nil,
                        onLabel: ((ControlLabel) -> Void)? = nil) -> Button {
        let button = Button()
        styleFlat(button, border: border)
        button.height = controlHeight
        button.padding = Thickness(left: 7, top: 0, right: 7, bottom: 0)
        button.verticalAlignment = .center
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 5
        if let code { row.children.append(glyph(code, size: 11.5, color: tint)) }
        let words = label(title, color: tint)
        let dim = detail.map { label("· \($0)", color: WindowsTheme.tertiaryText) }
        let controlLabel = ControlLabel(title: words, detail: dim)
        words.maxWidth = controlLabel.titleLimit
        row.children.append(words)
        if let dim {
            dim.maxWidth = 120
            row.children.append(dim)
        }
        onLabel?(controlLabel)
        if chevron { row.children.append(glyph(Glyph.chevronDown, size: 8, color: tint)) }
        button.content = row
        try? AutomationProperties.setName(button, name ?? title)
        return button
    }

    static func iconButton(_ code: String, name: String, size: Double = 12, foreground: ThemeColor,
                           fill: ThemeColor?, disabledFill: ThemeColor? = nil, radius: Double) -> Button {
        let button = Button()
        styleFlat(button, rest: fill?.brush, pointerOver: fill == nil ? nil : fill?.brush,
                  pressed: fill == nil ? nil : fill?.brush, disabled: disabledFill?.brush, radius: radius)
        button.width = buttonSize
        button.height = buttonSize
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.verticalAlignment = .center
        button.content = glyph(code, size: size, color: foreground)
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, name)
        return button
    }

    static func sendButton(name: String) -> Button {
        let button = iconButton(Glyph.arrowUp, name: name, size: 13, foreground: WindowsTheme.primaryActionForeground,
                                fill: WindowsTheme.primaryActionFill, disabledFill: WindowsTheme.subtleFill, radius: 6)
        enableSend(button, false)
        return button
    }

    static func stopButton(name: String) -> Button {
        iconButton(Glyph.stop, name: name, size: 11, foreground: white, fill: red, radius: buttonSize / 2)
    }

    static func enableSend(_ button: Button, _ enabled: Bool) {
        guard button.isEnabled != enabled else { return }
        button.isEnabled = enabled
        (button.content as? FontIcon)?.foreground
            = (enabled ? WindowsTheme.primaryActionForeground : WindowsTheme.tertiaryText).brush
    }

    static func contextRing(_ details: ContextUsageDetails) -> Button {
        let summary = details.summary
        let button = Button()
        styleFlat(button, radius: 12)
        button.width = 24
        button.height = 24
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.verticalAlignment = .center
        let ring = ProgressRing()
        ring.isIndeterminate = false
        ring.minimum = 0
        ring.maximum = 100
        ring.value = (summary.fraction ?? 0) * 100
        ring.minWidth = 0
        ring.minHeight = 0
        ring.width = 14
        ring.height = 14
        ring.background = ringTrack.brush
        ring.foreground = severityColor(summary.severity).brush
        button.content = ring
        try? AutomationProperties.setName(button, L10n.string("Context window"))
        try? ToolTipService.setToolTip(button, summary.help)

        let flyout = Flyout()
        var shown: Flyout?
        flyout.opened.addHandler { sender, _ in shown = sender as? Flyout }
        flyout.closed.addHandler { _, _ in shown = nil }
        let content = details.element { try? shown?.hide() }
        content.width = 292
        InterfaceFonts.shared.fill(flyout, with: content)
        button.flyout = flyout
        return button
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
    let attachments = Border()
    let suggestions = StackPanel()
    let leading = StackPanel()
    let trailing = StackPanel()
    let extras = StackPanel()
    let drop: ComposerDrop
    private let notice = TextBlock()
    private let noticePanel = StackPanel()
    private let reportButton = HyperlinkButton()
    private let publicReportButton = HyperlinkButton()
    private var report: PrivateFeedbackContext?
    private var reportPublicly: (@MainActor () -> Void)?
    private let limitPanel = StackPanel()
    private static let haloWidth: Double = 2.5
    private let shadow = CardShadow(cornerRadius: WindowsTheme.composerCornerRadius, fill: WindowsTheme.input)
    private let halo = Border()
    private let frame = Border()
    private let grid = Grid()
    private let bottom = Grid()
    private var modelLabel: ComposerParts.ControlLabel?
    private let metrics: Metrics
    private let shellBadge = Border()
    private(set) var isShellMode = false
    private static let shellFontSize: Double = 13

    @MainActor struct Metrics {
        var text: Thickness
        var minTextHeight: Double
        var lineLimit: Int
        var fontSize: Double
        var wrapsControls = false

        static let task = Metrics(text: Thickness(left: 15, top: 12, right: 15, bottom: 6), minTextHeight: 40,
                                  lineLimit: 8, fontSize: WindowsTheme.bodyFontSize,
                                  wrapsControls: true)
        static let newTask = Metrics(text: Thickness(left: 16, top: 16, right: 16, bottom: 12), minTextHeight: 44,
                                     lineLimit: 10, fontSize: WindowsTheme.bodyFontSize,
                                     wrapsControls: true)
    }

    init(metrics: Metrics) {
        self.metrics = metrics
        drop = ComposerDrop(on: view)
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
        frame.background = WindowsTheme.input.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.children.append(frame)
        drop.place(in: view)
        showFocus(false)

        for _ in 0..<7 {
            let row = RowDefinition()
            row.height = GridLength(value: 0, gridUnitType: .auto)
            grid.rowDefinitions.append(row)
        }
        top.spacing = 4
        top.margin = Thickness(left: 10, top: 8, right: 10, bottom: 0)
        top.visibility = .collapsed
        grid.children.append(top)

        attachments.margin = Thickness(left: 14, top: 10, right: 14, bottom: 0)
        try? Grid.setRow(attachments, 1)
        grid.children.append(attachments)

        try? Grid.setRow(suggestions, 2)
        grid.children.append(suggestions)

        styleField(metrics)
        try? Grid.setRow(field, 3)
        grid.children.append(field)
        makeShellBadge()

        notice.textWrapping = .wrap
        notice.isTextSelectionEnabled = true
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
        try? ToolTipService.setToolTip(reportButton, L10n.string("Tell the Yardlet team privately what happened"))
        reportButton.click.addHandler { [weak self] _, _ in
            if let self, let report = self.report { FeedbackDialog.open(report, from: self.view) }
        }
        publicReportButton.click.addHandler { [weak self] _, _ in self?.reportPublicly?() }
        noticePanel.children.append(ConversationStyle.row([reportButton, publicReportButton], spacing: 14))
        try? Grid.setRow(noticePanel, 4)
        grid.children.append(noticePanel)

        extras.margin = Thickness(left: metrics.text.left, top: 0, right: metrics.text.right, bottom: 0)
        limitPanel.spacing = 6
        limitPanel.visibility = .collapsed
        extras.children.append(limitPanel)
        try? Grid.setRow(extras, 5)
        grid.children.append(extras)

        bottom.margin = Thickness(left: 10, top: 0, right: 9, bottom: 9)
        bottom.columnSpacing = 7
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            bottom.columnDefinitions.append(column)
        }
        if metrics.wrapsControls {
            for _ in 0..<2 {
                let row = RowDefinition()
                row.height = GridLength(value: 0, gridUnitType: .auto)
                bottom.rowDefinitions.append(row)
            }
            trailing.horizontalAlignment = .right
            view.sizeChanged.addHandler { [weak self] _, change in
                guard let change, change.newSize.width != change.previousSize.width else { return }
                self?.fitFooter()
            }
        }
        leading.orientation = .horizontal
        leading.spacing = 4
        leading.verticalAlignment = .center
        bottom.children.append(leading)
        trailing.orientation = .horizontal
        trailing.spacing = 7
        trailing.verticalAlignment = .center
        try? Grid.setColumn(trailing, 1)
        bottom.children.append(trailing)
        try? Grid.setRow(bottom, 6)
        grid.children.append(bottom)
        frame.child = grid

        field.gotFocus.addHandler { [weak self] _, _ in self?.showFocus(true) }
        field.lostFocus.addHandler { [weak self] _, _ in self?.showFocus(false) }
    }

    private func makeShellBadge() {
        let words = ComposerParts.label("PowerShell", size: 12)
        words.foreground = WindowsTheme.accentText.brush
        shellBadge.child = words
        shellBadge.background = WindowsTheme.subtleFill.brush
        shellBadge.cornerRadius = ComposerParts.corners(9)
        shellBadge.padding = Thickness(left: 7, top: 1, right: 7, bottom: 2)
        shellBadge.margin = metrics.text
        shellBadge.horizontalAlignment = .left
        shellBadge.verticalAlignment = .top
        shellBadge.visibility = .collapsed
        try? ToolTipService.setToolTip(shellBadge, L10n.string("Run as a shell command"))
        try? Grid.setRow(shellBadge, 3)
        grid.children.append(shellBadge)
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
        frame.borderBrush = (isShellMode ? WindowsTheme.accent
                             : isFocused ? WindowsTheme.composerFocusBorder : WindowsTheme.separator).brush
        shadow.isRaised = isFocused
        halo.visibility = isFocused ? .visible : .collapsed
    }

    func fitTaskControls(modelLabel: ComposerParts.ControlLabel?) {
        self.modelLabel = modelLabel
        fitFooter()
    }

    private func fitFooter() {
        let width = view.actualWidth - frame.borderThickness.left - frame.borderThickness.right
            - bottom.margin.left - bottom.margin.right
        guard width > 0 else { return }

        func idealWidth(_ element: UIElement) -> Double {
            try? element.measure(.init(width: .infinity, height: .infinity))
            return Double(element.desiredSize.width)
        }
        if let modelLabel {
            modelLabel.title.maxWidth = modelLabel.titleLimit
            modelLabel.detail?.visibility = .visible
        }
        let fullTrailing = idealWidth(trailing)
        let wraps = idealWidth(leading) + bottom.columnSpacing + fullTrailing > width
        try? Grid.setColumnSpan(leading, wraps ? 2 : 1)
        try? Grid.setRow(trailing, wraps ? 1 : 0)
        try? Grid.setColumn(trailing, wraps ? 0 : 1)
        try? Grid.setColumnSpan(trailing, wraps ? 2 : 1)
        trailing.margin = Thickness(left: 0, top: wraps ? 6 : 0, right: 0, bottom: 0)

        guard fullTrailing > width, let modelLabel else { return }
        modelLabel.detail?.visibility = .collapsed
        let overflow = max(0, idealWidth(trailing) - width)
        modelLabel.title.maxWidth = max(0, idealWidth(modelLabel.title) - overflow)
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

    func showLimit(_ limit: PlanLimit?, switchAccount: (@MainActor () -> Void)? = nil,
                   send: (@MainActor () -> Void)? = nil) {
        limitPanel.children.clear()
        limitPanel.visibility = limit == nil ? .collapsed : .visible
        guard let limit, let send else { return }
        let line = TextBlock()
        line.text = limit.message + " " + limit.warning
        line.textWrapping = .wrap
        line.fontSize = 12
        limitPanel.children.append(line)
        func action(_ title: String, _ perform: @escaping @MainActor () -> Void) {
            let button = ComposerKeys.sendButton(title, action: perform)
            button.isEnabled = true
            limitPanel.children.append(button)
        }
        if let switchAccount { action(L10n.string("Switch account"), switchAccount) }
        action(L10n.string("Send anyway"), send)
    }

    func showNotice(_ text: String?, report: PrivateFeedbackContext? = nil, reportPublicly: (@MainActor () -> Void)? = nil) {
        let text = text ?? ""
        notice.text = text
        self.report = report
        self.reportPublicly = reportPublicly
        reportButton.visibility = report == nil ? .collapsed : .visible
        publicReportButton.visibility = reportPublicly == nil ? .collapsed : .visible
        noticePanel.visibility = text.isEmpty ? .collapsed : .visible
    }

    func placed(top: Double = 6, bottom: Double = 16) -> FrameworkElement {
        view.maxWidth = WindowsTheme.conversationColumnWidth
        view.horizontalAlignment = .stretch
        let frame = Grid()
        frame.padding = Thickness(left: WindowsTheme.conversationInset, top: top, right: WindowsTheme.conversationInset,
                                  bottom: bottom)
        frame.children.append(view)
        return frame
    }
}
