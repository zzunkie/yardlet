import Foundation
import UWP
import WinUI

@MainActor
enum ChoiceSegments {
    static let mostChoices = 3
    static let height = Look.today.partHeight + 2 * Look.today.inset

    @MainActor
    struct Look {
        var partHeight: Double = 22
        var inset: Double = 2
        var spacing: Double = 2
        var side: Double = 10
        var wordSize: Double = 12
        var trackRadius: Double = 7
        var partRadius: Double = 6
        var track = WindowsTheme.subtleFill
        var plate = WindowsTheme.elevated
        var line = WindowsTheme.separator
        var boldensChosen = false

        static let today = Look()
    }

    static func make(named name: String, options: [(value: String, title: String)], glyphs: [String] = [], selected: String,
                     look: Look = .today, pick: @escaping @MainActor (String) -> Void) -> FrameworkElement {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = look.spacing
        for (index, option) in options.enumerated() {
            let glyph = glyphs.indices.contains(index) ? glyphs[index] : nil
            row.children.append(part(option.title, glyph: glyph, of: name, look: look) { sender in
                guard let part = sender.parent as? Grid, part.children.getAt(0)?.visibility != .visible else { return }
                if let row = part.parent as? StackPanel { show(index, in: row) }
                pick(option.value)
            })
        }
        show(options.firstIndex { $0.value == selected }, in: row)
        let track = Border()
        track.background = look.track.brush
        track.cornerRadius = ConversationStyle.corners(look.trackRadius)
        track.padding = Thickness(left: look.inset, top: look.inset, right: look.inset, bottom: look.inset)
        track.child = row
        return track
    }

    static func fit(_ control: FrameworkElement, in width: Double) {
        guard let track = ((control as? ContentControl)?.content ?? control) as? Border, let row = track.child as? StackPanel
        else { return }
        let parts = (0..<row.children.size).compactMap { row.children.getAt($0) as? Grid }
        guard parts.count > 1, parts.count == Int(row.children.size) else { return }
        let whole = parts.reduce(2 * Double(parts.count + 1)) { $0 + Double($1.desiredSize.width) }
        row.orientation = whole > width ? .vertical : .horizontal
    }

    private static func part(_ title: String, glyph: String?, of name: String, look: Look,
                             press: @escaping @MainActor (Button) -> Void) -> Grid {
        let raised = Border(), button = Button()
        raised.background = look.plate.brush
        raised.borderBrush = look.line.brush
        raised.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        raised.cornerRadius = ConversationStyle.corners(look.partRadius)
        raised.isHitTestVisible = false
        ComposerParts.styleFlat(button, radius: look.partRadius)
        SidebarStyle.least(look.partHeight, of: button)
        button.padding = Thickness(left: look.side, top: 0, right: look.side, bottom: 0)
        button.horizontalAlignment = .stretch
        if let glyph {
            button.content = ConversationStyle.icon(glyph, size: 13)
            try? ToolTipService.setToolTip(button, title)
        } else {
            button.content = words(title, look: look)
        }
        try? AutomationProperties.setName(button, title)
        try? AutomationProperties.setHelpText(button, name)
        button.click.addHandler { sender, _ in
            guard let button = sender as? Button else { return }
            press(button)
        }
        let part = Grid()
        part.children.append(raised)
        part.children.append(button)
        return part
    }

    private static func words(_ title: String, look: Look) -> FrameworkElement {
        guard look.boldensChosen else {
            return ComposerParts.label(title, size: look.wordSize, color: WindowsTheme.secondaryText)
        }
        let widest = ComposerParts.label(title, size: look.wordSize, weight: 600)
        widest.opacity = 0
        try? AutomationProperties.setAccessibilityView(widest, .raw)
        let shown = ComposerParts.label(title, size: look.wordSize, weight: 400)
        shown.horizontalAlignment = .center
        let both = Grid()
        both.children.append(widest)
        both.children.append(shown)
        return both
    }

    static func parts(in track: Border) -> [(holder: Grid, button: Button)] {
        guard let row = track.child as? StackPanel else { return [] }
        return (0..<row.children.size).compactMap { index in
            guard let holder = row.children.getAt(index) as? Grid, let button = holder.children.getAt(1) as? Button
            else { return nil }
            return (holder, button)
        }
    }

    static func explain(_ hint: String, named name: String, in track: Border) {
        guard let row = track.child as? StackPanel else { return }
        for index in 0..<row.children.size {
            guard let button = (row.children.getAt(index) as? Grid)?.children.getAt(1) as? Button else { continue }
            try? AutomationProperties.setHelpText(button, hint.isEmpty ? name : name + "\n" + hint)
        }
    }

    static func choose(_ index: Int, in track: Border) -> Bool {
        guard let row = track.child as? StackPanel, index < Int(row.children.size) else { return false }
        show(index, in: row)
        return true
    }

    private static func show(_ chosen: Int?, in row: StackPanel) {
        for index in 0..<Int(row.children.size) {
            guard let part = row.children.getAt(UInt32(index)) as? Grid, let button = part.children.getAt(1) as? Button
            else { continue }
            let isOn = index == chosen
            part.children.getAt(0)?.visibility = isOn ? .visible : .collapsed
            let color = (isOn ? WindowsTheme.text : WindowsTheme.secondaryText).brush
            (button.content as? TextBlock)?.foreground = color
            (button.content as? FontIcon)?.foreground = color
            if let words = (button.content as? Grid)?.children.getAt(1) as? TextBlock {
                words.foreground = color
                words.fontWeight = UWP.FontWeight(weight: isOn ? 600 : 400)
            }
            try? AutomationProperties.setItemStatus(button, isOn ? L10n.string("Selected") : "")
        }
    }
}

@MainActor
enum ChoiceRadios {
    static func make(named name: String, options: [YardletSetting.Choice], selected: String,
                     pick: @escaping @MainActor (String) -> Void) -> StackPanel {
        let list = StackPanel()
        list.spacing = 2
        for option in options {
            let button = button(option.title, detail: option.detail ?? "")
            button.isChecked = option.value == selected
            button.checked.addHandler { _, _ in pick(option.value) }
            list.children.append(button)
        }
        try? AutomationProperties.setName(list, name)
        return list
    }

    static func offset(_ args: KeyRoutedEventArgs) -> Int? {
        guard args.key == .up || args.key == .down,
              !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return nil }
        return args.key == .up ? -1 : 1
    }

    static func takeKeys(of radios: [RadioButton], in content: UIElement) {
        content.previewKeyDown.addHandler { _, args in
            guard let args, let radio = args.originalSource as? RadioButton,
                  let place = radios.firstIndex(where: { $0 == radio }) else { return }
            if let offset = offset(args) {
                args.handled = true
                let next = radios[(place + offset + radios.count) % radios.count]
                _ = try? next.focus(.keyboard)
                next.isChecked = true
            } else if args.key == .enter, args.keyStatus.wasKeyDown || radio.isChecked != true {
                args.handled = true
                if !args.keyStatus.wasKeyDown { radio.isChecked = true }
            }
        }
    }

    static func button(_ title: String, detail: String) -> RadioButton {
        let words = StackPanel()
        words.spacing = 2
        words.children.append(SettingsGroup.text(title, isTitle: true))
        if !detail.isEmpty { words.children.append(SettingsGroup.text(detail)) }
        let button = RadioButton()
        button.content = words
        button.minWidth = 0
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.verticalContentAlignment = .top
        try? AutomationProperties.setName(button, title)
        try? AutomationProperties.setHelpText(button, detail)
        return button
    }
}
