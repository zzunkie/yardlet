import UWP
import WinUI

@MainActor
final class ComposerSpeedChoices {
    let view = StackPanel()
    var onPick: @MainActor (_ id: String, _ value: String) -> Void = { _, _ in }
    private static let mostCapsules = 3
    private var drawn: ProviderCapabilitySelector?
    private var toggle: ToggleSwitch?
    private var capsules: [ComposerPickerCapsule] = []
    private var rows: [ComposerPickerRow] = []
    private var mark: FontIcon?
    private var chosen: TextBlock?
    private var about: TextBlock?
    private var isFollowing = false

    var needsArrows: Bool { capsules.contains { ComposerPickerParts.hasFocus($0.button) } }
    var held: WinUI.Control? { controls.first(where: ComposerPickerParts.hasFocus) }
    var first: WinUI.Control? { view.visibility == .visible ? controls.first(where: \.isEnabled) : nil }

    func show(_ speed: ProviderCapabilitySelector?, isEnabled: Bool) {
        view.visibility = speed == nil ? .collapsed : .visible
        guard let speed else { return }
        var same = speed
        if let drawn { same.currentValue = drawn.currentValue }
        let held = same == drawn ? nil : heldPlace
        if same != drawn { build(speed) }
        drawn = speed
        follow(speed, isEnabled: isEnabled)
        if let held { focus(held) }
    }

    private var controls: [WinUI.Control] {
        let buttons = capsules.map(\.button) + rows.map(\.button)
        return toggle.map { [$0] } ?? buttons
    }

    private var heldPlace: Int? { controls.firstIndex(where: ComposerPickerParts.hasFocus) }

    private func focus(_ place: Int) {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.focus(place) }) else { return }
        try? view.updateLayout()
        let controls = controls
        _ = try? (controls.indices.contains(place) ? controls[place] : controls.first)?.focus(.programmatic)
    }

    private func build(_ speed: ProviderCapabilitySelector) {
        toggle = nil
        capsules = []
        rows = []
        chosen = nil
        about = nil
        view.children.clear()
        view.children.append(ComposerPickerParts.line())
        view.children.append(speed.isBinarySpeedSwitch ? switchRow(speed) : choices(speed))
    }

    private func follow(_ speed: ProviderCapabilitySelector, isEnabled: Bool) {
        let isElevated = !["", "default", "off"].contains(speed.currentValue)
        mark?.foreground = (isElevated ? WindowsTheme.accent : WindowsTheme.secondaryText).brush
        if let toggle {
            isFollowing = true
            toggle.isOn = speed.currentValue == "on"
            isFollowing = false
            toggle.isEnabled = isEnabled
            return
        }
        for (choice, capsule) in zip(speed.choices, capsules) {
            capsule.show(isSelected: choice.value == speed.currentValue, isEnabled: isEnabled)
        }
        for (choice, row) in zip(speed.choices, rows) {
            row.show(isSelected: choice.value == speed.currentValue, isEnabled: isEnabled)
        }
        chosen?.text = ProviderCapabilityAccessibility.selectedChoiceName(for: speed)
        chosen?.foreground = (isElevated ? WindowsTheme.accentText : WindowsTheme.text).brush
        let description = speed.choices.first { $0.value == speed.currentValue }?.description ?? ""
        if let about { WholeWords.show(description, in: about) }
        about?.visibility = description.isEmpty ? .collapsed : .visible
    }

    private func pick(_ value: String) {
        guard let drawn, value != drawn.currentValue else { return }
        onPick(drawn.id, value)
    }

    private func switchRow(_ speed: ProviderCapabilitySelector) -> UIElement {
        let words = StackPanel()
        words.spacing = 1
        words.verticalAlignment = .center
        words.children.append(ComposerParts.label(speed.name, color: WindowsTheme.text, weight: 400))
        if let description = speed.description, !description.isEmpty { words.children.append(Self.gray(description)) }
        let toggle = SettingsGroup.toggle(named: speed.name)
        toggle.verticalAlignment = .center
        toggle.toggled.addHandler { [weak self] _, _ in
            guard let self, !self.isFollowing, let toggle = self.toggle else { return }
            self.pick(toggle.isOn ? "on" : "off")
            if let drawn = self.drawn { self.follow(drawn, isEnabled: toggle.isEnabled) }
        }
        toggle.tapped.addHandler { _, args in args?.handled = true }
        let plate = Border()
        plate.tapped.addHandler { [weak self] _, args in
            guard let toggle = self?.toggle, toggle.isEnabled else { return }
            args?.handled = true
            toggle.isOn.toggle()
        }
        self.toggle = toggle
        let row = Grid()
        row.columnSpacing = 8
        row.minHeight = ComposerPickerParts.rowHeight
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let bolt = bolt(size: 12)
        try? Grid.setColumn(words, 1)
        try? Grid.setColumn(toggle, 2)
        for part in [bolt, words, toggle] as [FrameworkElement] { row.children.append(part) }
        let outset = ComposerPickerParts.rowOutset
        plate.background = ComposerParts.clear
        plate.cornerRadius = ConversationStyle.corners(7)
        plate.margin = ComposerPickerParts.sides(-outset)
        plate.padding = ComposerPickerParts.sides(outset - ComposerPickerParts.sectionOutset)
        plate.pointerEntered.addHandler { [weak self] sender, _ in
            guard self?.toggle?.isEnabled == true else { return }
            (sender as? Border)?.background = WindowsTheme.hoverFill.brush
        }
        plate.pointerExited.addHandler { sender, _ in (sender as? Border)?.background = ComposerParts.clear }
        plate.child = row
        return plate
    }

    private func choices(_ speed: ProviderCapabilitySelector) -> UIElement {
        let section = StackPanel()
        section.spacing = 6
        section.margin = ComposerPickerParts.sides(-ComposerPickerParts.sectionOutset, top: 6, bottom: 6)
        let top = Grid()
        top.columnSpacing = 6
        SidebarStyle.columns(top, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let title = ComposerPickerParts.heading(speed.name)
        let chosen = ComposerParts.label("", color: WindowsTheme.text, weight: 600)
        chosen.horizontalAlignment = .right
        try? AutomationProperties.setAccessibilityView(chosen, .raw)
        try? Grid.setColumn(title, 1)
        try? Grid.setColumn(chosen, 2)
        for part in [bolt(size: 11), title, chosen] as [FrameworkElement] { top.children.append(part) }
        section.children.append(top)
        self.chosen = chosen
        section.children.append(speed.choices.count <= Self.mostCapsules ? capsuleRow(speed) : list(speed))
        let about = Self.gray("")
        section.children.append(about)
        self.about = about
        return section
    }

    private func capsuleRow(_ speed: ProviderCapabilitySelector) -> UIElement {
        let row = Grid()
        row.columnSpacing = 6
        row.xyFocusKeyboardNavigation = .enabled
        SidebarStyle.columns(row, speed.choices.map { _ in SidebarStyle.star })
        capsules = speed.choices.map { choice in
            ComposerPickerCapsule(choice, height: 24) { [weak self] in self?.pick(choice.value) }
        }
        for (index, capsule) in capsules.enumerated() {
            try? Grid.setColumn(capsule.button, Int32(index))
            row.children.append(capsule.button)
        }
        return row
    }

    private func list(_ speed: ProviderCapabilitySelector) -> UIElement {
        let list = StackPanel()
        list.spacing = 2
        list.margin = ComposerPickerParts.sides(ComposerPickerParts.sectionOutset)
        rows = speed.choices.map { choice in
            ComposerPickerRow(choice) { [weak self] in self?.pick(choice.value) }
        }
        for row in rows { list.children.append(row.button) }
        return list
    }

    private func bolt(size: Double) -> FontIcon {
        let bolt = ComposerParts.glyph(ComposerParts.Glyph.skill, size: size)
        mark = bolt
        return bolt
    }

    private static func gray(_ words: String) -> TextBlock {
        ConversationStyle.prose(words, size: ConversationStyle.captionSize, tone: .secondary, selectable: false)
    }
}
