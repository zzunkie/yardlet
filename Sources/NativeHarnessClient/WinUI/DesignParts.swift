import Foundation
import UWP
import WinUI

@MainActor
enum DesignParts {
    static let wordSize = Double(DesignTypeMetrics.control)
    static let captionSize = Double(DesignTypeMetrics.caption)

    static func sides(_ left: Double, _ top: Double = 0, _ right: Double? = nil, _ bottom: Double? = nil) -> Thickness {
        Thickness(left: left, top: top, right: right ?? left, bottom: bottom ?? top)
    }

    static func even(_ width: Double) -> Thickness { Thickness(left: width, top: width, right: width, bottom: width) }

    static func sign(_ code: String, size: Double = 12) -> FontIcon {
        let icon = FontIcon()
        icon.glyph = code
        icon.fontSize = size
        icon.verticalAlignment = .center
        return icon
    }

    static func words(_ title: String, size: Double = wordSize, weight: UInt16 = 600) -> TextBlock {
        let block = TextBlock()
        block.text = title
        block.fontSize = size
        block.fontWeight = UWP.FontWeight(weight: weight)
        block.textWrapping = .noWrap
        block.textTrimming = .characterEllipsis
        block.maxLines = 1
        block.verticalAlignment = .center
        return block
    }

    static func ring(around control: WinUI.Control) {
        control.useSystemFocusVisuals = true
        control.focusVisualMargin = even(-Double(DesignFocusRingMetrics.outset))
        control.focusVisualPrimaryBrush = WindowsTheme.focus.brush
        control.focusVisualPrimaryThickness = even(Double(DesignFocusRingMetrics.width))
        control.focusVisualSecondaryThickness = even(0)
    }

    static func keepRound(_ control: WinUI.Control, height: Double) {
        control.cornerRadius = ConversationStyle.corners(height / 2)
        control.sizeChanged.addHandler { sender, change in
            guard let control = sender as? WinUI.Control, let change,
                  change.newSize.height != change.previousSize.height else { return }
            control.cornerRadius = ConversationStyle.corners(Double(change.newSize.height) / 2)
        }
    }

    static func fill(_ resources: ResourceDictionary?, as part: WindowsDesignPart, prefix: String = "Button",
                     outline: ThemeColor = DesignPartColors.outline) {
        let states: [(String, WindowsDesignPart.State)] = [("", .rest), ("PointerOver", .hovered), ("Pressed", .pressed),
                                                           ("Disabled", .disabled)]
        for (suffix, state) in states {
            _ = resources?.insert(prefix + "Background" + suffix, DesignPartColors.fill(part, state).brush)
            _ = resources?.insert(prefix + "Foreground" + suffix, DesignPartColors.words(part, state).brush)
            _ = resources?.insert(prefix + "BorderBrush" + suffix, outline.brush)
        }
    }

    static func dress(_ button: ContentControl, as part: WindowsDesignPart, prefix: String = "Button",
                      outline: ThemeColor = DesignPartColors.outline) {
        fill(button.resources, as: part, prefix: prefix, outline: outline)
        button.background = DesignPartColors.fill(part, .rest).brush
        button.foreground = DesignPartColors.words(part, .rest).brush
        button.borderBrush = outline.brush
        button.borderThickness = even(1)
        button.backgroundSizing = .outerBorderEdge
        button.horizontalContentAlignment = .center
        button.verticalContentAlignment = .center
        button.minWidth = 0
        ring(around: button)
    }

    static func shape(_ button: ContentControl, _ size: WindowsDesignButtonSize) {
        SidebarStyle.least(size.height, of: button)
        button.padding = sides(size.side - 1, 1)
        button.fontSize = wordSize
        keepRound(button, height: size.height)
    }

    static func button(_ title: String, as part: WindowsDesignPart = .plain, size: WindowsDesignButtonSize = .regular,
                       sign code: String? = nil, key: String? = nil, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        dress(button, as: part)
        shape(button, size)
        button.content = face(title, as: part, sign: code, key: key).view
        try? AutomationProperties.setName(button, title)
        if let key { try? AutomationProperties.setAcceleratorKey(button, key) }
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func face(_ title: String, as part: WindowsDesignPart, sign code: String?,
                     key: String?) -> (view: StackPanel, sign: FontIcon?, title: TextBlock) {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 7
        let icon = code.map { sign($0) }
        if let icon { row.children.append(icon) }
        let isQuiet = part == .quiet || part == .quietDestructive
        let words = words(title, weight: isQuiet ? 500 : 600)
        row.children.append(words)
        if let key {
            let keys = self.words(key, weight: 500)
            keys.opacity = 0.8
            try? AutomationProperties.setAccessibilityView(keys, .raw)
            row.children.append(keys)
        }
        return (row, icon, words)
    }

    static func iconButton(_ code: String, name: String, hint: String? = nil, isProminent: Bool = false,
                           side: Double = WindowsDesignTool.round.width, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        dress(button, as: isProminent ? .primary : .quiet)
        SidebarStyle.leastSquare(side, of: button)
        button.padding = even(0)
        button.content = sign(code, size: side * Double(DesignIconButtonMetrics.glyphShare))
        keepRound(button, height: side)
        try? AutomationProperties.setName(button, name)
        HoverHint.show(hint ?? name, on: button)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func splitButton(_ title: String, isPrimary: Bool = false, menuName: String, menu: MenuFlyout,
                            action: @escaping @MainActor () -> Void) -> SplitButton {
        typealias Split = DesignSplitButtonMetrics
        let part: WindowsDesignPart = isPrimary ? .primary : .plain
        let button = SplitButton()
        dress(button, as: part, prefix: "SplitButton", outline: ConversationStyle.clear)
        let arrow = isPrimary ? DesignPartColors.words(.primary, .rest) : WindowsTheme.secondaryText
        let divider = isPrimary ? DesignPartColors.accentDivider : DesignPartColors.edge
        for (key, color) in [("ForegroundSecondary", arrow), ("ForegroundSecondaryPressed", arrow), ("BorderBrushDivider", divider)] {
            _ = button.resources?.insert("SplitButton" + key, color.brush)
        }
        _ = button.resources?.insert("SplitButtonSecondaryButtonSize",
                                     Double(Split.menuLeading + Split.chevron + Split.menuTrailing))
        SidebarStyle.least(WindowsDesignButtonSize.regular.height, of: button)
        button.padding = sides(Double(Split.leading), 1, Double(Split.trailing))
        keepRound(button, height: WindowsDesignButtonSize.regular.height)
        button.content = words(title)
        button.fontSize = wordSize
        button.fontWeight = UWP.FontWeight(weight: 600)
        try? AutomationProperties.setName(button, title)
        try? AutomationProperties.setHelpText(button, menuName)
        button.click.addHandler { _, _ in action() }
        DesignMenus.dress(menu)
        button.flyout = menu
        return button
    }

    static func rule() -> Border {
        let rule = Border()
        rule.height = 1
        rule.background = WindowsTheme.separator.brush
        return rule
    }
}

@MainActor
final class DesignWaitingButton {
    let view: Button
    private let sign: FontIcon?
    private let face: StackPanel
    private let layers = Grid()
    private let part: WindowsDesignPart
    private let action: @MainActor () -> Void

    var isWaiting = false {
        didSet { if isWaiting != oldValue { show() } }
    }

    init(_ title: String, as part: WindowsDesignPart = .plain, size: WindowsDesignButtonSize = .regular,
         sign code: String? = nil, action: @escaping @MainActor () -> Void) {
        view = Button()
        self.action = action
        self.part = part
        let parts = DesignParts.face(title, as: part, sign: code, key: nil)
        face = parts.view
        sign = parts.sign
        DesignParts.dress(view, as: part)
        DesignParts.shape(view, size)
        layers.children.append(face)
        view.content = layers
        try? AutomationProperties.setName(view, title)
        view.click.addHandler { [weak self] _, _ in
            guard let self, !self.isWaiting else { return }
            self.action()
        }
    }

    private func show() {
        if let sign { sign.opacity = isWaiting ? 0 : 1 } else { face.opacity = isWaiting ? 0 : 1 }
        if isWaiting {
            let spinner = DesignProgressParts.spinner(color: DesignPartColors.words(part, .rest), track: nil)
            spinner.horizontalAlignment = sign == nil ? .center : .left
            layers.children.append(spinner)
        } else {
            layers.children.removeAtEnd()
        }
        let status = isWaiting ? L10n.string("In progress") : ""
        try? AutomationProperties.setItemStatus(view, status)
        if isWaiting, view.focusState != .unfocused { ScreenReader.say(status, from: view) }
    }
}

@MainActor
final class DesignTool {
    let view = Grid()
    let button = Button()
    private let plate = Border()
    private let icon: FontIcon
    private let kind: WindowsDesignTool

    var isOn = false {
        didSet { if isOn != oldValue { show() } }
    }

    init(_ kind: WindowsDesignTool, _ code: String, name: String, hint: String? = nil,
         action: @escaping @MainActor () -> Void) {
        self.kind = kind
        icon = DesignParts.sign(code, size: kind.glyph)
        plate.background = DesignPartColors.chosen.brush
        plate.cornerRadius = ConversationStyle.corners(kind.radius(height: kind.height))
        plate.isHitTestVisible = false
        plate.visibility = .collapsed
        DesignParts.dress(button, as: kind.part)
        button.minWidth = kind.width
        button.minHeight = kind.height
        button.horizontalAlignment = .stretch
        button.verticalAlignment = .stretch
        button.padding = DesignParts.even(0)
        button.content = icon
        button.cornerRadius = plate.cornerRadius
        view.verticalAlignment = .center
        view.children.append(plate)
        view.children.append(button)
        if kind != .sidebar {
            view.sizeChanged.addHandler { [weak self] _, _ in self?.keepRound() }
        }
        try? AutomationProperties.setName(button, name)
        HoverHint.show(hint ?? name, on: button)
        button.click.addHandler { _, _ in action() }
    }

    private func keepRound() {
        let corners = ConversationStyle.corners(kind.radius(height: view.actualHeight))
        plate.cornerRadius = corners
        button.cornerRadius = corners
    }

    private func show() {
        plate.visibility = isOn ? .visible : .collapsed
        if kind.part == .quiet {
            if isOn {
                icon.foreground = WindowsTheme.text.brush
            } else {
                try? icon.clearValue(IconElement.foregroundProperty)
            }
        }
        try? AutomationProperties.setItemStatus(button, isOn ? L10n.string("Selected") : "")
    }

    static func group(_ tools: [DesignTool]) -> DesignPanel {
        typealias Group = DesignToolGroupMetrics
        let isAlone = tools.count == 1
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = Double(Group.gap)
        row.verticalAlignment = .center
        row.margin = DesignParts.even(-DesignPanel.Kind.control.border)
        for tool in tools { row.children.append(tool.view) }
        let panel = DesignPanel(.control, row)
        panel.view.minHeight = Double(DesignMetrics.button)
        panel.view.verticalAlignment = .center
        panel.view.horizontalAlignment = .left
        panel.padding = DesignParts.sides(isAlone ? 0 : Double(Group.padding))
        return panel
    }
}
