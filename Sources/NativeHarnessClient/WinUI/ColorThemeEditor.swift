import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ColorThemeEditor {
    let preset: FrameworkElement
    let font = Border()
    let view: StackPanel
    private(set) var places: [String: FrameworkElement] = [:]

    private let model = AppearanceThemeDraft()
    private let log = QAEventLog.shared
    private let choice: Button
    private let choiceTitle: TextBlock
    private let dot = Ellipse()
    private let dotFill = SolidColorBrush(.paper(0))
    private var listedPreset: YardletAccentPreference?
    private var listedFont: InterfaceFont?
    private var swatches: [Swatch] = []
    private let failures = StackPanel()
    private let save: Button
    private let reset: Button
    private var changes: (any NSObjectProtocol)?
    private static let columnWidth: Double = 64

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
        preset = ConversationStyle.row([dot, choice], spacing: 8)
        save = SettingsGroup.button(L10n.string("Save")) {}
        reset = SettingsGroup.button(L10n.string("Reset to defaults")) {}
        let rows = StackPanel()
        view = rows
        build(rows)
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
        follow()
    }

    private func saved() {
        model.save()
        log.write(model.failures.isEmpty ? "colors: saved" : "colors: \(model.failures.count) pairs are too close")
    }

    private func build(_ rows: StackPanel) {
        let heads = columns("", isHeading: true) { mode in
            let words = SettingsGroup.text(mode.title)
            words.horizontalAlignment = .center
            return words
        }
        rows.children.append(heads)
        for field in ThemeField.allCases {
            let row = columns(field.title) { [self] mode in swatch(field, mode) }
            places[SettingsSearch.Anchor.themeColor(field.rawValue)] = row
            rows.children.append(row)
        }
        failures.spacing = 4
        failures.margin = Thickness(left: 0, top: 6, right: 0, bottom: 0)
        rows.children.append(failures)
        let ends = Grid()
        ends.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        SidebarStyle.columns(ends, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        ends.children.append(reset)
        try? Grid.setColumn(save, 2)
        ends.children.append(save)
        rows.children.append(ends)
    }

    private func columns(_ title: String, isHeading: Bool = false, _ make: (ThemeMode) -> FrameworkElement) -> Grid {
        let row = Grid()
        row.minHeight = isHeading ? 0 : 40
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.pixels(Self.columnWidth), SidebarStyle.pixels(Self.columnWidth)])
        let words = SettingsGroup.text(title, isTitle: true)
        words.verticalAlignment = .center
        row.children.append(words)
        for (index, mode) in ThemeMode.allCases.enumerated() {
            let element = make(mode)
            element.horizontalAlignment = .center
            element.verticalAlignment = .center
            try? Grid.setColumn(element, Int32(index + 1))
            row.children.append(element)
        }
        return row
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
        button.padding = Thickness(left: 4, top: 4, right: 4, bottom: 4)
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
        if choice.flyout == nil || draft.selectedPreset != listedPreset {
            listedPreset = draft.selectedPreset
            choiceTitle.text = draft.selectedPreset?.title ?? L10n.string("Custom")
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
        save.isEnabled = draft != saved
        reset.isEnabled = draft != ColorTheme() || saved != ColorTheme()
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
        let menu = MenuFlyout()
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
