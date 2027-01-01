import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ColorThemeEditor {
    var view: Border { group.view }
    private(set) var swatchGrid: ThemeSwatchGrid?
    private(set) var places: [String: FrameworkElement] = [:]

    private let model = AppearanceThemeDraft()
    private let log = QAEventLog.shared
    private let group = SettingsGroup()
    private let font = Border()
    private let choice: Button
    private let choiceTitle: TextBlock
    private let dot = Ellipse()
    private let dotFill = SolidColorBrush(.paper(0))
    private var listedPreset: YardletAccentPreference?
    private var listedFont: InterfaceFont?
    private var swatches: [Swatch] = []
    private let failures = StackPanel()
    private let foot = StackPanel()
    private let save: Button
    private let reset: Button
    nonisolated(unsafe) private var changes: (any NSObjectProtocol)?
    private static let columnWidth: Double = 54

    private struct Swatch {
        let field: ThemeField
        let mode: ThemeMode
        let fill: SolidColorBrush
    }

    init() {
        let title = YardletSetting.accent.title
        var label: ComposerParts.ControlLabel?
        choice = ComposerParts.control(title: "", chevron: true, tint: WindowsTheme.text, name: title) { label = $0 }
        choice.background = WindowsTheme.subtleFill.brush
        _ = choice.resources?.insert("ButtonBackground", WindowsTheme.subtleFill.brush)
        choiceTitle = label?.title ?? TextBlock()
        dot.width = 12
        dot.height = 12
        dot.fill = dotFill
        dot.stroke = WindowsTheme.strongSeparator.brush
        dot.strokeThickness = 1
        dot.verticalAlignment = .center
        save = SettingsGroup.button(L10n.string("Save")) {}
        reset = SettingsGroup.button(L10n.string("Reset to defaults")) {}
        build(ConversationStyle.row([dot, choice], spacing: 8))
        save.click.addHandler { [weak self] _, _ in self?.saved() }
        reset.click.addHandler { [weak self] _, _ in
            self?.model.reset()
            self?.log.write("colors: reset")
        }
        changes = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.model.refresh() }
        }
        view.actualThemeChanged.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.draw() }
        }
        WindowsTheme.followColors(self) { [weak self] in
            Task { @MainActor in self?.draw() }
        }
        follow()
    }

    deinit {
        if let changes { NotificationCenter.default.removeObserver(changes) }
    }

    private func pick(_ preset: YardletAccentPreference) {
        model.select(preset)
        log.write("colors: preset \(preset.rawValue)")
        saved()
        guard !model.failures.isEmpty else { return }
        Task { @MainActor in try? self.foot.startBringIntoView() }
    }

    private func saved() {
        model.save()
        log.write(model.failures.isEmpty ? "colors: saved" : "colors: \(model.failures.count) pairs are too close")
    }

    private func build(_ preset: FrameworkElement) {
        if SettingsStyle.look.isDesign {
            swatchGrid = ThemeSwatchGrid { [weak self] in self?.pick($0) }
        } else {
            places[YardletSetting.accent.id] = group.append(
                SettingsGroup.row(title: YardletSetting.accent.title, control: preset).row)
        }
        let interfaceFont = PlatformAppearanceSettings.font
        places[interfaceFont.id] = group.append(SettingsGroup.row(title: interfaceFont.title, control: font).row)
        for field in ThemeField.allCases {
            let colors = pair { mode in swatch(field, mode) }
            let row = SettingsGroup.row(title: field.title, control: colors, wraps: false).row
            let place = SettingsSearch.Anchor.themeColor(field.rawValue)
            guard field == ThemeField.allCases.first else {
                places[place] = group.append(row)
                continue
            }
            let first = StackPanel()
            first.spacing = 12
            first.children.append(heads())
            first.children.append(row)
            group.append(first)
            places[place] = row
        }
        failures.spacing = 4
        let ends = Grid()
        SidebarStyle.columns(ends, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        ends.children.append(reset)
        try? Grid.setColumn(save, 2)
        ends.children.append(save)
        KeyboardRest.prepare(foot)
        foot.spacing = 8
        foot.children.append(failures)
        foot.children.append(ends)
        group.append(foot)
    }

    private func pair(_ make: (ThemeMode) -> FrameworkElement) -> StackPanel {
        ConversationStyle.row(ThemeMode.allCases.map { mode in
            let element = make(mode)
            element.width = Self.columnWidth
            return element
        }, spacing: 8)
    }

    private func heads() -> StackPanel {
        let heads = pair { mode in
            let words = SettingsGroup.text(mode.title)
            words.textAlignment = .center
            return words
        }
        heads.horizontalAlignment = .right
        return heads
    }

    private func swatch(_ field: ThemeField, _ mode: ThemeMode) -> FrameworkElement {
        let fill = SolidColorBrush(.paper(0))
        swatches.append(Swatch(field: field, mode: mode, fill: fill))
        let well = Border()
        well.width = 36
        well.height = 20
        well.background = fill
        well.borderBrush = WindowsTheme.strongSeparator.brush
        well.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        well.cornerRadius = ConversationStyle.corners(5)
        let name = L10n.format("%@ · %@", mode.title, field.title)
        let button = ConversationStyle.plainButton(well, name: name) {}
        button.padding = Thickness(left: 0, top: 2, right: 0, bottom: 2)
        button.horizontalContentAlignment = .center
        try? ToolTipService.setToolTip(button, name)
        let flyout = Flyout()
        flyout.opening.addHandler { [weak self] sender, _ in
            guard let self, let flyout = sender as? Flyout else { return }
            flyout.content = self.picker(field, mode)
        }
        flyout.closed.addHandler { sender, _ in (sender as? Flyout)?.content = nil }
        button.flyout = flyout
        return button
    }

    private func picker(_ field: ThemeField, _ mode: ThemeMode) -> UIElement {
        let picker = ColorPicker()
        picker.isAlphaEnabled = false
        picker.isMoreButtonVisible = false
        picker.colorSpectrumShape = .box
        picker.color = UWP.Color(color(field, mode))
        picker.colorChanged.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            self.model.set(ThemeTone(args.newColor).rgb, for: field, in: mode)
        }
        return picker
    }

    private func color(_ field: ThemeField, _ mode: ThemeMode) -> ThemeTone {
        if let skin = WindowsDesignSkins.shown(model.draft, system: PlatformAppearanceSettings.systemAccent)?[mode] {
            let shown: DesignColor = switch field {
            case .accent: skin.accent
            case .background: skin.main
            case .text: skin.text
            }
            return ThemeTone(shown)
        }
        let tones = WindowsColorTheme(model.draft, system: PlatformAppearanceSettings.systemAccent)[mode]
        return switch field {
        case .accent: tones.accent
        case .background: tones[.canvas]
        case .text: tones.text ?? (mode == .light ? .black : .white)
        }
    }

    private func follow() {
        withObservationTracking { draw() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func draw() {
        let draft = model.draft, saved = model.saved
        if let swatchGrid {
            swatchGrid.show(draft.selectedPreset, in: WindowsTheme.isDark ? .dark : .light,
                            system: PlatformAppearanceSettings.systemAccent)
        } else if choice.flyout == nil || draft.selectedPreset != listedPreset {
            listedPreset = draft.selectedPreset
            choiceTitle.text = draft.selectedPreset?.title ?? L10n.string("Custom")
            ComposerParts.showValue(choiceTitle.text, of: choice)
            choice.flyout = menu(draft)
        }
        if draft.font != listedFont {
            listedFont = draft.font
            font.child = fontChoice(draft.font)
        }
        dotFill.color = UWP.Color(color(.accent, WindowsTheme.isDark ? .dark : .light))
        for swatch in swatches { swatch.fill.color = UWP.Color(color(swatch.field, swatch.mode)) }
        failures.children.clear()
        for failure in model.failures {
            let line = SettingsGroup.text(failure.message)
            line.foreground = ComposerParts.orange.brush
            failures.children.append(line)
        }
        failures.visibility = model.failures.isEmpty ? .collapsed : .visible
        let canSave = draft != saved, canReset = draft != ColorTheme() || saved != ColorTheme()
        if !canSave && save.focusState != .unfocused || !canReset && reset.focusState != .unfocused {
            KeyboardRest.take(in: foot)
        }
        save.isEnabled = canSave
        reset.isEnabled = canReset
    }

    private func fontChoice(_ font: InterfaceFont) -> FrameworkElement {
        SettingsGroup.choice(named: PlatformAppearanceSettings.font.title,
                             options: InterfaceFont.onWindows.map { ($0.rawValue, $0.title) },
                             selected: font.onWindows.rawValue) { [weak self] value in
            guard let font = InterfaceFont(rawValue: value) else { return }
            self?.listedFont = font
            self?.model.draft.font = font
            self?.log.write("colors: font \(value)")
        }
    }

    private func menu(_ draft: ColorTheme) -> MenuFlyout {
        let menu = DesignMenus.menu(of: .settingsLook)
        func add(_ title: String, isChosen: Bool, pick: (@MainActor () -> Void)?) {
            let item = RadioMenuFlyoutItem()
            item.text = title
            item.groupName = "color preset"
            item.isChecked = isChosen
            item.isEnabled = pick != nil
            if let pick { item.click.addHandler { _, _ in pick() } }
            menu.items.append(item)
        }
        func add(_ preset: YardletAccentPreference) {
            add(preset.title, isChosen: draft.selectedPreset == preset) { [weak self] in
                self?.model.select(preset)
                self?.log.write("colors: preset \(preset.rawValue)")
            }
        }
        func head(_ title: String) {
            menu.items.append(MenuFlyoutSeparator())
            let item = MenuFlyoutItem()
            item.text = title
            item.isEnabled = false
            menu.items.append(item)
        }
        if draft.selectedPreset == nil { add(L10n.string("Custom"), isChosen: true, pick: nil) }
        add(.system)
        head(L10n.string("Color themes"))
        for preset in YardletAccentPreference.completePresets { add(preset) }
        head(L10n.string("Accent only"))
        for preset in YardletAccentPreference.accentOnlyPresets { add(preset) }
        return menu
    }
}
