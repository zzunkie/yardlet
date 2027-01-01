import Foundation
import UWP
import WinUI

@MainActor
enum ConversationStyle {

    static let turnSpacing: Double = 15

    static func markHistoryMatch(_ element: UIElement) -> (@MainActor () -> Void)? {
        let fill = WindowsTheme.historyMatchFill.brush, round = corners(8)
        let before: (background: Brush?, corners: CornerRadius)
        let paint: @MainActor (Brush?, CornerRadius) -> Void
        switch element {
        case let stack as StackPanel:
            before = (stack.background, stack.cornerRadius)
            paint = { stack.background = $0; stack.cornerRadius = $1 }
        case let grid as Grid:
            before = (grid.background, grid.cornerRadius)
            paint = { grid.background = $0; grid.cornerRadius = $1 }
        case let border as Border:
            before = (border.background, border.cornerRadius)
            paint = { border.background = $0; border.cornerRadius = $1 }
        default: return nil
        }
        paint(fill, round)
        try? AutomationProperties.setItemStatus(element, L10n.string("History match"))
        return {
            paint(before.background, before.corners)
            try? AutomationProperties.setItemStatus(element, "")
        }
    }

    static let itemSpacing: Double = 10
    static let topPadding: Double = 24
    static let bottomPadding: Double = 28
    static let sentMessageLeadingSpace: Double = 96
    static let look = ConversationLook.shown
    static let sentBubbleMaximumWidth = look.bubbleWidth
    static let sentBubbleCornerRadius = look.bubbleRadius
    static let cardCornerRadius: Double = 10
    static let sentBubblePadding = Thickness(left: look.bubbleSide, top: look.bubbleAbove, right: look.bubbleSide,
                                             bottom: look.bubbleAbove)
    static var surfaceEdge: ThemeColor { look.isDesign ? WindowsTheme.quietEdge : WindowsTheme.separator }
    static let proseLineSpacing: Double = 5
    static let statusLineSize = look.lineSize
    static let summarySize = look.summarySize
    static let statusLineHeight: Double = 24

    static let captionSize: Double = 12
    static let calloutSize: Double = 13
    static let bodySize: Double = 14
    static var codeSize: Double { CodeFont.shared.size(12.5) }
    static var smallCodeSize: Double { CodeFont.shared.size(12) }
    static let codeTitleSize = captionSize

    static func lineHeight(_ size: Double) -> Double { (size * 4 / 3).rounded() }
    static func proseLineHeight(_ size: Double) -> Double { lineHeight(size) + proseLineSpacing }
    static func spaceBelow(_ size: Double = bodySize) -> Double {
        max(0, proseLineHeight(size) - lineHeight(TextScale.shared.value.size(size)))
    }

    static func codeFont() -> FontFamily { CodeFont.shared.family() }

    static let orange = Tint(light: .rgb(1, 0.584, 0), dark: .rgb(1, 0.624, 0.039), design: \.warn)
    static let blue = Tint(light: .rgb(0, 0.478, 1), dark: .rgb(0.039, 0.518, 1), design: \.name)
    static let red = Tint(light: .rgb(1, 0.231, 0.188), dark: .rgb(1, 0.271, 0.227), design: \.bad)
    static let green = Tint(light: .rgb(0.157, 0.804, 0.255), dark: .rgb(0.196, 0.843, 0.294), design: \.ok)
    static let gray = Tint(light: .ink(0.5), dark: .paper(0.55), design: \.text2)
    static let codeString = ThemeColor(light: .rgb(0.17, 0.39, 0.22), dark: .rgb(0.65, 0.84, 0.60), design: \.ok)
    static let codeKeyword = ThemeColor(light: .rgb(0.45, 0.21, 0.64), dark: .rgb(0.83, 0.67, 0.96), design: \.keyword)
    static let codeNumber = ThemeColor(light: .rgb(0.12, 0.34, 0.62), dark: .rgb(0.58, 0.77, 0.96), design: \.name)
    static func codeColor(_ kind: TranscriptCodeSyntax.Kind) -> ThemeColor {
        switch kind {
        case .comment: WindowsTheme.secondaryText
        case .string: codeString
        case .keyword: codeKeyword
        case .number: codeNumber
        }
    }
    static let buttonFill = ThemeColor(light: .ink(0.07), dark: .paper(0.12), design: \.fill)
    static let buttonFillOver = ThemeColor(light: .ink(0.10), dark: .paper(0.16), design: \.fillHover)
    static let buttonFillPressed = ThemeColor(light: .ink(0.14), dark: .paper(0.20), design: \.fill)
    private static let primaryFillOver = ThemeColor(light: .rgba(0.20, 0.20, 0.20, 0.88), dark: .rgba(0.88, 0.88, 0.88, 0.88),
                                               design: { $0.accentShade(light: 0.88, dark: 0.88) })
    private static let primaryFillPressed = ThemeColor(light: .rgba(0.20, 0.20, 0.20, 0.8), dark: .rgba(0.88, 0.88, 0.88, 0.8),
                                                  design: { $0.accentShade(light: 0.8, dark: 0.8) })
    static var prominentForeground: ThemeColor { WindowsTheme.onAccent }
    static let clear = ThemeColor(light: .ink(0), dark: .paper(0))

    enum Tone {
        case primary, secondary, tertiary
    }

    static func brush(_ tone: Tone) -> SolidColorBrush {
        switch tone {
        case .primary: WindowsTheme.text.brush
        case .secondary: WindowsTheme.secondaryText.brush
        case .tertiary: WindowsTheme.tertiaryText.brush
        }
    }

    static func text(_ string: String, size: Double = bodySize, tone: Tone = .primary, semibold: Bool = false,
                     selectable: Bool = true, wraps: Bool = true) -> TextBlock {
        let block = TextBlock()
        block.text = string
        block.fontSize = size
        block.foreground = brush(tone)
        block.textWrapping = wraps ? .wrap : .noWrap
        block.textReadingOrder = .detectFromContent
        if !wraps { block.textTrimming = .characterEllipsis }
        block.isTextSelectionEnabled = selectable
        if selectable { WindowsTheme.dressSelection(of: block) }
        if semibold { block.fontWeight = UWP.FontWeight(weight: 600) }
        return block
    }

    static func prose(_ string: String, size: Double = bodySize, tone: Tone = .primary, semibold: Bool = false,
                      selectable: Bool = true) -> TextBlock {
        let block = text("", size: size, tone: tone, semibold: semibold, selectable: selectable)
        WholeWords.show(string, in: block)
        WholeWords.offerCopy(on: block, changes: string.isEmpty)
        return block
    }

    static func steadyDigits(_ blocks: TextBlock...) {
        for block in blocks { try? Typography.setNumeralAlignment(block, .tabular) }
    }

    static func steady(_ block: TextBlock) -> TextBlock {
        steadyDigits(block)
        return block
    }

    static func icon(_ glyph: String, size: Double = 12, brush: SolidColorBrush = WindowsTheme.secondaryText.brush) -> FontIcon {
        let icon = FontIcon()
        icon.glyph = glyph
        icon.fontSize = size
        icon.foreground = brush
        icon.verticalAlignment = .center
        return icon
    }

    static func caret(isOpen: Bool, size: Double = 8) -> FontIcon {
        icon(isOpen ? Glyph.chevronDown : Glyph.chevronRight, size: size, brush: WindowsTheme.tertiaryText.brush)
    }

    static func spinner(size: Double = 12) -> ProgressRing {
        let ring = ProgressRing()
        ring.isActive = true
        ring.minWidth = 0
        ring.minHeight = 0
        ring.width = size
        ring.height = size
        ring.verticalAlignment = .center
        return ring
    }

    static func row(_ children: [UIElement], spacing: Double = 6) -> StackPanel {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = spacing
        for child in children { row.children.append(child) }
        return row
    }

    static func row(_ children: [UIElement], shortening index: Int, spacing: Double = 6) -> Grid {
        ConversationWorkLines.wordsRow(children.enumerated().map { ($0.element, $0.offset == index) }, spacing: spacing)
    }

    static func line(_ mark: FrameworkElement, _ words: TextBlock, spacing: Double = 6) -> Grid {
        let size = (mark as? FontIcon)?.fontSize ?? mark.height
        mark.margin = Thickness(left: 0, top: max(0, (lineHeight(words.fontSize) - size) / 2), right: 0, bottom: 0)
        return marked(mark, words, spacing: spacing)
    }

    static func marked(_ mark: FrameworkElement, _ words: FrameworkElement, spacing: Double = 10) -> Grid {
        mark.verticalAlignment = .top
        let row = Grid()
        row.columnSpacing = spacing
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        try? Grid.setColumn(words, 1)
        row.children.append(mark)
        row.children.append(words)
        return row
    }

    static func dressSurface(_ frame: Border, fill: ThemeColor, edge: ThemeColor, radius: Double) {
        frame.background = fill.brush
        frame.borderBrush = edge.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = corners(radius)
        if look.isDesign { frame.backgroundSizing = .outerBorderEdge }
    }

    static func dressNotice(_ frame: Border, tint: Tint, fill: Double, line: Double, padding: Double) {
        let room = look.noticePadding(padding)
        frame.padding = Thickness(left: room, top: room, right: room, bottom: room)
        dressSurface(frame, fill: look.isDesign ? WindowsTheme.userBubbleFill : tint.opacity(fill),
                     edge: look.isDesign ? WindowsTheme.quietEdge : tint.opacity(line), radius: look.noticeRadius)
    }

    static func corners(_ radius: Double) -> CornerRadius {
        CornerRadius(topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius)
    }

    static func plainButton(_ content: UIElement, name: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = content
        button.padding = Thickness(left: 2, top: 0, right: 2, bottom: 0)
        button.minWidth = 0
        button.minHeight = 0
        button.horizontalAlignment = .left
        button.horizontalContentAlignment = .left
        button.cornerRadius = corners(4)
        paint(button, prefix: "Button", fill: clear, over: WindowsTheme.hoverFill, pressed: WindowsTheme.selectedFill)
        try? AutomationProperties.setName(button, name)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func disclosure(_ content: UIElement, name: String, isOpen: Bool,
                           toggle: @escaping @MainActor (Bool) -> Void) -> ToggleButton {
        let button = ToggleButton()
        button.content = content
        button.isChecked = isOpen
        button.padding = Thickness(left: 2, top: 0, right: 2, bottom: 0)
        button.minWidth = 0
        button.minHeight = 0
        button.horizontalAlignment = .left
        button.horizontalContentAlignment = .left
        button.cornerRadius = corners(4)
        for state in ["", "Checked"] {
            paint(button, prefix: "ToggleButton", state: state, fill: clear, over: WindowsTheme.hoverFill,
                  pressed: WindowsTheme.selectedFill)
        }
        try? AutomationProperties.setName(button, name)
        button.checked.addHandler { _, _ in toggle(true) }
        button.unchecked.addHandler { _, _ in toggle(false) }
        return button
    }

    static func compactButton(_ title: String = "") -> Button {
        let button = Button()
        button.content = title
        button.fontSize = captionSize
        button.minHeight = 24
        button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        button.cornerRadius = corners(6)
        return button
    }

    static func grayButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = compactButton(title)
        paintGray(button, prefix: "Button")
        try? AutomationProperties.setName(button, title)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func paintGray(_ button: ContentControl, prefix: String) {
        paint(button, prefix: prefix, fill: buttonFill, over: buttonFillOver, pressed: buttonFillPressed,
              border: WindowsTheme.separator)
    }

    static func prominentButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = compactButton(title)
        paint(button, prefix: "Button", fill: WindowsTheme.accent, over: WindowsTheme.accent, pressed: WindowsTheme.accent,
              foreground: prominentForeground, fillsBorder: true)
        try? AutomationProperties.setName(button, title)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func primaryButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = compactButton(title)
        button.fontSize = calloutSize
        button.fontWeight = UWP.FontWeight(weight: 500)
        button.padding = Thickness(left: 8, top: 2, right: 8, bottom: 3)
        paint(button, prefix: "Button", fill: WindowsTheme.primaryActionFill, over: primaryFillOver, pressed: primaryFillPressed,
              foreground: WindowsTheme.primaryActionForeground, fillsBorder: true,
              disabled: (WindowsTheme.subtleFill, WindowsTheme.tertiaryText))
        try? AutomationProperties.setName(button, title)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func paint(_ button: ContentControl, prefix: String, state: String = "", fill: ThemeColor,
                              over: ThemeColor, pressed: ThemeColor, foreground: ThemeColor? = nil,
                              border: ThemeColor? = nil, fillsBorder: Bool = false,
                              disabled: (fill: ThemeColor, foreground: ThemeColor)? = nil) {
        let resources = button.resources!
        let stroke = border ?? clear
        let states: [(String, ThemeColor)] = [("", fill), ("PointerOver", over), ("Pressed", pressed),
                                             ("Disabled", disabled?.fill ?? fill)]
        for (suffix, color) in states {
            _ = resources.insert(prefix + "Background" + state + suffix, color.brush)
            _ = resources.insert(prefix + "BorderBrush" + state + suffix, (fillsBorder ? color : stroke).brush)
            if let foreground {
                let words = suffix == "Disabled" ? disabled?.foreground ?? foreground : foreground
                _ = resources.insert(prefix + "Foreground" + state + suffix, words.brush)
            }
        }
        button.background = fill.brush
        let line: Double = border == nil && !fillsBorder ? 0 : 1
        button.borderBrush = (fillsBorder ? fill : stroke).brush
        button.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        if let foreground { button.foreground = foreground.brush }
    }

    @discardableResult
    static func copy(_ text: String, html: String? = nil, tells: Bool = true) -> Bool {
        let package = DataPackage()
        let isPacked = (try? package.setText(ClipboardWords.windowsLines(text))) != nil
        if let html { try? package.setHtmlFormat(ClipboardHTML.document(html)) }
        let isCopied = isPacked && WindowsKeptCopies.put(package)
        if tells || isCopied { tellCopied(isCopied) }
        return isCopied
    }

    static var notCopied: String { L10n.string("Nothing was copied. Another app is using the clipboard. Try again.") }

    static func tellCopied(_ isCopied: Bool) {
        if isCopied { LocalRefusals.shared.clear(.copying) } else { WindowsBeep.refuse(notCopied, about: .copying) }
    }

    static func copyButton(_ title: String, payload: @escaping @MainActor () -> String?) -> Button {
        let mark = icon(Glyph.copy, size: 12)
        let words = text(title, size: captionSize, tone: .secondary, selectable: false, wraps: false)
        let feedback = CopyFeedback(title, mark: mark, words: words)
        let button = plainButton(row([mark, words], spacing: 5), name: title) {}
        button.click.addHandler { sender, _ in
            if let payload = payload() { feedback.show(copy(payload, tells: false), on: sender as? Button) }
        }
        button.padding = Thickness(left: 2, top: 1, right: 4, bottom: 1)
        return button
    }

    static func runInTerminalButton(_ action: @escaping @MainActor () -> Void) -> Button {
        actionButton(L10n.string("Run in terminal"), glyph: Glyph.terminal, action: action)
    }

    static func actionButton(_ title: String, glyph: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = plainButton(row([icon(glyph, size: 12),
                                      text(title, size: captionSize, tone: .secondary, selectable: false, wraps: false)],
                                     spacing: 5), name: title, action: action)
        button.padding = Thickness(left: 2, top: 1, right: 4, bottom: 1)
        return button
    }

    static func fitLabels(of row: StackPanel, in area: FrameworkElement, beside space: Double = 0) {
        let state = LabelState()
        area.sizeChanged.addHandler { _, change in
            guard let width = change.map({ Double($0.newSize.width) }), width > space else { return }
            if state.needed == nil {
                try? row.measure(.init(width: .infinity, height: .infinity))
                state.needed = Double(row.desiredSize.width)
            }
            let fits = (state.needed ?? 0) <= width - space
            guard fits != state.areShown else { return }
            state.areShown = fits
            for index in 0..<row.children.size {
                guard let button = row.children.getAt(index) as? Button, let parts = button.content as? StackPanel,
                      parts.children.size > 1 else { continue }
                parts.children.getAt(parts.children.size - 1)?.visibility = fits ? .visible : .collapsed
                let name = (try? AutomationProperties.getName(button)) ?? ""
                try? ToolTipService.setToolTip(button, fits ? nil : name)
            }
        }
    }

    private final class LabelState {
        var needed: Double?
        var areShown = true
    }

    static func revealOnHover(_ actions: UIElement, in area: UIElement, time: MessageTimeLabel? = nil) {
        revealOnHover([actions], in: area, time: time)
    }

    static func revealOnHover(_ actions: [UIElement], in area: UIElement, time: MessageTimeLabel? = nil) {
        guard !actions.isEmpty else { return }
        for action in actions { action.opacity = 0 }
        let state = HoverState()
        let update = {
            let isShown = state.isOver || state.hasFocus
            if isShown { time?.refresh() }
            for action in actions { action.opacity = isShown ? 1 : 0 }
        }
        area.pointerEntered.addHandler { _, _ in
            state.isOver = true
            update()
        }
        area.pointerExited.addHandler { _, _ in
            state.isOver = false
            update()
        }
        area.gotFocus.addHandler { _, _ in
            state.hasFocus = true
            update()
        }
        area.lostFocus.addHandler { _, _ in
            state.hasFocus = false
            update()
        }
    }

    private final class HoverState {
        var isOver = false
        var hasFocus = false
    }

    enum Glyph {
        static let chevronRight = "\u{E76C}"
        static let chevronDown = "\u{E70D}"
        static let chevronUp = "\u{E70E}"
        static let chevronLeft = "\u{E76B}"
        static let copy = "\u{E8C8}"
        static let terminal = "\u{E756}"
        static let check = "\u{E73E}"
        static let warning = "\u{E7BA}"
        static let shield = "\u{EA18}"
        static let question = "\u{E897}"
        static let cancel = "\u{E711}"
        static let error = "\u{E783}"
        static let clock = "\u{E823}"
        static let list = "\u{E8FD}"
        static let picture = "\u{E8B9}"
        static let lightbulb = "\u{EA80}"
        static let sync = "\u{E895}"
        static let gear = "\u{E713}"
        static let message = "\u{E8BD}"
        static let circle = "\u{EA3A}"
        static let circleFill = "\u{EA3B}"
        static let edit = "\u{E70F}"
        static let report = "\u{ED15}"
        static let branch = "\u{F003}"
        static let undo = "\u{E7A7}"
        static let compact = "\u{E73F}"
        static let gauge = "\u{EC4A}"
        static let info = "\u{E946}"
    }
}

@MainActor
final class Tint {
    private let light: UWP.Color
    private let dark: UWP.Color
    private let design: ThemeColor.Role
    private var shades: [Int: ThemeColor] = [:]
    let solid: ThemeColor

    init(light: UWP.Color, dark: UWP.Color, design: @escaping ThemeColor.Role) {
        self.light = light
        self.dark = dark
        self.design = design
        solid = ThemeColor(light: light, dark: dark, design: design)
    }

    func opacity(_ opacity: Double) -> ThemeColor {
        let key = Int((opacity * 1000).rounded())
        if let shade = shades[key] { return shade }
        let shade = ThemeColor(light: light.opacity(opacity), dark: dark.opacity(opacity),
                               design: { [design] in DesignColor(design($0).rgb, opacity) })
        shades[key] = shade
        return shade
    }
}

private extension UWP.Color {
    func opacity(_ opacity: Double) -> UWP.Color {
        UWP.Color(a: UInt8((Double(a) * min(max(opacity, 0), 1)).rounded()), r: r, g: g, b: b)
    }
}
