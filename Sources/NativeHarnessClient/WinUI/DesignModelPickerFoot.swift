import Foundation
import UWP
import WinUI

@MainActor
final class DesignModelPickerFoot {
    let view: FrameworkElement
    var onEffort: @MainActor (String) -> Bool = { _ in false }
    var onSpeed: @MainActor (String) -> Bool = { _ in false }
    private static let side: Double = 14
    private static let gap: Double = 14
    private static let labelGap: Double = 9
    private static let accountWidth: Double = 150
    private let width: Double
    private let isFolded: Bool
    private let effortRow = StackPanel()
    private let effortLabel: TextBlock
    private let speedPlace = Border()
    private let accountPlace = Border()
    private var labelWidth = 0.0
    private var efforts: [[String]] = []
    private var shownEffort = ""
    private var switcher: DesignSwitcher?
    private var shownSpeed: ModelPickerLayout.Choices?
    private var toggle: ToggleSwitch?
    private var isFollowing = false
    private var shownAccount: (key: String, title: String, name: String, isInteractive: Bool)?
    private var accountWords: TextBlock?
    private var accountButton: Button?
    private var attached: AnyObject?

    init(width: Double, isFolded: Bool) {
        self.width = width
        self.isFolded = isFolded
        effortLabel = DesignParts.words(L10n.string("Reasoning effort"), size: DesignParts.captionSize, weight: 400)
        effortLabel.foreground = WindowsTheme.secondaryText.brush
        try? AutomationProperties.setAccessibilityView(effortLabel, .raw)
        effortRow.orientation = .horizontal
        effortRow.spacing = Self.labelGap
        effortRow.verticalAlignment = .center
        effortRow.children.append(effortLabel)
        speedPlace.verticalAlignment = .center
        accountPlace.verticalAlignment = .center
        accountPlace.horizontalAlignment = .right
        let line = Grid()
        line.columnSpacing = Self.gap
        let parts = (isFolded ? [] : [effortRow]) + [speedPlace, accountPlace] as [FrameworkElement]
        SidebarStyle.columns(line, parts.dropLast().map { _ in SidebarStyle.auto } + [SidebarStyle.star])
        for (index, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(index))
            line.children.append(part)
        }
        line.verticalAlignment = .center
        let whole = Border()
        whole.minHeight = Double(DesignPickerMetrics.foot)
        whole.padding = DesignParts.sides(Self.side, isFolded ? 10 : 2)
        if isFolded {
            let lines = StackPanel()
            lines.spacing = 8
            lines.children.append(effortRow)
            lines.children.append(line)
            whole.child = lines
        } else {
            whole.child = line
        }
        view = whole
    }

    func show(_ layout: ModelPickerLayout, effort: String?, account: DesignModelPickerAccount?) {
        showEffort(layout.effort, current: effort)
        showSpeed(layout.speed, isSwitch: layout.speedSwitch)
        show(account)
        view.visibility = layout.showsBottom || account != nil ? .visible : .collapsed
    }

    func arrange() {
        guard let switcher, effortRow.visibility == .visible else { return }
        if effortLabel.visibility == .visible { labelWidth = Double(effortLabel.desiredSize.width) + Self.labelGap }
        let beside = isFolded ? [] : [speedPlace, accountPlace].map { Double($0.desiredSize.width) }.filter { $0 > 0 }
        let room = beside.reduce(width - 2 * Self.side) { $0 - $1 - Self.gap }
        switcher.fit(in: room - labelWidth)
        if !switcher.showsSegments { switcher.fit(in: room) }
        let hidesLabel = switcher.showsSegments && Double(switcher.view.desiredSize.width) + labelWidth > room + 0.5
        effortLabel.visibility = hidesLabel ? .collapsed : .visible
    }

    private func showEffort(_ effort: ModelPickerLayout.Choices?, current: String?) {
        effortRow.visibility = effort == nil ? .collapsed : .visible
        guard let effort else { return }
        shownEffort = current ?? ""
        let face = effort.rows.map { [$0.value, $0.name] }
        if face != efforts || switcher == nil {
            efforts = face
            if let old = switcher {
                var index: UInt32 = 0
                if effortRow.children.indexOf(old.view, &index) { effortRow.children.removeAt(index) }
            }
            let next = DesignSwitcher(named: L10n.string("Reasoning effort"),
                                      options: effort.rows.map { ($0.value, $0.name) }, selected: shownEffort) { [weak self] in
                self?.pickEffort($0)
            }
            effortLabel.visibility = .visible
            effortRow.children.append(next.view)
            switcher = next
            return
        }
        switcher?.choose(shownEffort)
    }

    private func pickEffort(_ value: String) {
        if !onEffort(value) { switcher?.choose(shownEffort) }
    }

    private func showSpeed(_ speed: ModelPickerLayout.Choices?, isSwitch: Bool) {
        guard speed != shownSpeed else { return }
        let isSame = speed.map(Self.face) == shownSpeed.map(Self.face) && (toggle != nil) == isSwitch
        shownSpeed = speed
        speedPlace.visibility = speed == nil ? .collapsed : .visible
        guard let speed else { return }
        if isSame {
            isFollowing = true
            toggle?.isOn = speed.current == "on"
            isFollowing = false
            if toggle == nil {
                _ = SettingsGroup.choose(speed.rows.firstIndex(where: \.isSelected), in: speedPlace.child)
            }
            return
        }
        toggle = nil
        speedPlace.child = isSwitch ? speedSwitch(speed) : speedChoice(speed)
    }

    private static func face(_ choices: ModelPickerLayout.Choices) -> [String] {
        [choices.selectorID, choices.name] + choices.rows.flatMap { [$0.value, $0.name] }
    }

    private func speedChoice(_ speed: ModelPickerLayout.Choices) -> Button {
        DesignChoiceParts.choice(named: speed.name, options: speed.rows.map { ($0.value, $0.name) },
                                 selected: speed.current ?? "") { [weak self] in self?.pickSpeed($0) }
    }

    private func speedSwitch(_ speed: ModelPickerLayout.Choices) -> StackPanel {
        let row = StackPanel(), words = DesignParts.words(speed.name, weight: 400)
        let toggle = SettingsGroup.toggle(named: speed.name)
        words.foreground = WindowsTheme.text.brush
        try? AutomationProperties.setAccessibilityView(words, .raw)
        toggle.verticalAlignment = .center
        toggle.isOn = speed.current == "on"
        toggle.toggled.addHandler { [weak self] _, _ in
            guard let self, !self.isFollowing, let toggle = self.toggle else { return }
            self.pickSpeed(toggle.isOn ? "on" : "off")
        }
        self.toggle = toggle
        toggle.tapped.addHandler { _, args in args?.handled = true }
        row.background = ComposerParts.clear
        row.tapped.addHandler { [weak self] _, args in
            args?.handled = true
            guard let toggle = self?.toggle, toggle.isEnabled else { return }
            toggle.isOn.toggle()
        }
        row.orientation = .horizontal
        row.spacing = 8
        row.children.append(words)
        row.children.append(toggle)
        return row
    }

    private func pickSpeed(_ value: String) {
        guard let speed = shownSpeed, value != speed.current, !onSpeed(value) else { return }
        let isSwitch = toggle != nil
        shownSpeed = nil
        showSpeed(speed, isSwitch: isSwitch)
    }

    private func show(_ account: DesignModelPickerAccount?) {
        let next = account.map { (key: $0.key, title: $0.title, name: $0.name, isInteractive: $0.isInteractive) }
        accountPlace.visibility = next == nil ? .collapsed : .visible
        guard let account, let next else {
            accountPlace.child = nil
            shownAccount = nil
            attached = nil
            return
        }
        defer { shownAccount = next }
        if let shownAccount, shownAccount.key == next.key, shownAccount.isInteractive == next.isInteractive {
            guard shownAccount.title != next.title || shownAccount.name != next.name else { return }
            accountWords?.text = next.title
            return tell(next.name)
        }
        let words = DesignParts.words(account.title, weight: 500)
        words.maxWidth = TextScale.shared.value.width(Self.accountWidth, holding: DesignParts.wordSize)
        accountWords = words
        accountButton = account.isInteractive ? capsule(account, words) : nil
        if accountButton == nil { words.foreground = WindowsTheme.secondaryText.brush }
        accountPlace.child = accountButton ?? words
        tell(next.name)
    }

    private func capsule(_ account: DesignModelPickerAccount, _ words: TextBlock) -> Button {
        let button = Button(), row = StackPanel()
        DesignParts.dress(button, as: .plain)
        DesignParts.shape(button, .small)
        button.padding = DesignParts.sides(12, 1, 10)
        row.orientation = .horizontal
        row.spacing = 7
        row.children.append(words)
        row.children.append(DesignParts.sign(ComposerParts.Glyph.chevronDown, size: 9))
        button.content = row
        try? AutomationProperties.setName(button, L10n.string("Account"))
        if let press = account.press { button.click.addHandler { _, _ in PressOnce.act(press) } }
        attached = account.attach?(button)
        return button
    }

    private func tell(_ name: String) {
        if let accountButton {
            ComposerParts.showValue(name, of: accountButton)
            try? ToolTipService.setToolTip(accountButton, name)
        } else if let accountWords {
            try? AutomationProperties.setName(accountWords, L10n.format("Account: %@", name))
            try? ToolTipService.setToolTip(accountWords, name)
        }
    }
}
