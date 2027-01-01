import Foundation

enum ThemeMode: String, CaseIterable {
    case light, dark
    var title: String { self == .dark ? L10n.string("Dark") : L10n.string("Light") }
}

enum ThemeField: String, CaseIterable {
    case accent, background, text
    var title: String {
        switch self {
        case .accent: L10n.string("Accent")
        case .background: L10n.string("Background")
        case .text: L10n.string("Text color")
        }
    }
    var key: WritableKeyPath<ThemeColors, ThemeRGB?> {
        switch self {
        case .accent: \.accent
        case .background: \.background
        case .text: \.text
        }
    }
}

struct ThemeColors: Hashable, Codable {
    var accent: ThemeRGB?
    var background: ThemeRGB?
    var text: ThemeRGB?
}

extension YardletAccentPreference {
    private static let colors: [Self: (light: ThemeColors, dark: ThemeColors)] = {
        func swatch(_ accent: String, _ background: String? = nil, _ text: String? = nil) -> ThemeColors {
            ThemeColors(accent: ThemeRGB(accent), background: background.flatMap(ThemeRGB.init),
                        text: text.flatMap(ThemeRGB.init))
        }
        return [
            .ink: (swatch("#143B6B"), swatch("#8CB8FA")),
            .grove: (swatch("#14664A"), swatch("#7AD1AD")),
            .iris: (swatch("#5C45AB"), swatch("#B8A6FA")),
            .nord: (swatch("#5E81AC", "#FEFEFE", "#2E3440"), swatch("#88C0D0", "#20242D", "#ECEFF4")),
            .catppuccin: (swatch("#8839EF", "#FEFEFE", "#4C4F69"), swatch("#CBA6F7", "#1E1E2E", "#CDD6F4")),
            .ember: (swatch("#943F20", "#FFFFFE", "#3B2823"), swatch("#F3AB82", "#211714", "#F7E7DA")),
            .tidepool: (swatch("#006C68", "#FEFFFF", "#193537"), swatch("#75D7CB", "#102326", "#D5F3EE")),
        ]
    }()

    static var completePresets: [Self] { allCases.filter { $0.colors(in: .light).background != nil } }
    static var accentOnlyPresets: [Self] { allCases.filter { $0 != .system && $0.colors(in: .light).background == nil } }

    func designPalette(in mode: ThemeMode) -> DesignPalette? {
        switch (self, mode) {
        case (.moss, .light): .moss
        case (.slate, .light): .slate
        case (.plum, .light): .plum
        case (.abyss, .dark): .abyss
        case (.blackPlum, .dark): .blackPlum
        default: nil
        }
    }

    func colors(in mode: ThemeMode) -> ThemeColors {
        if NewDesign.shows(.colors), Self.newDesignCases.contains(self) {
            let named = designPalette(in: mode), palette = named ?? .standard(in: mode)
            return ThemeColors(accent: named?.accent, background: palette.main, text: palette.ink)
        }
        let pair = Self.colors[self]
        return (mode == .light ? pair?.light : pair?.dark) ?? ThemeColors()
    }
}

enum InterfaceFont: String, CaseIterable, Codable {
    case system, serif, rounded
    var title: String {
        switch self {
        case .system: L10n.string("System")
        case .serif: L10n.string("Serif")
        case .rounded: L10n.string("Rounded")
        }
    }
}

struct ColorTheme: Hashable, Codable {
    static let key = "YardletColorTheme"
    var preset = YardletAccentPreference.system
    var light = ThemeColors()
    var dark = ThemeColors()
    var font = InterfaceFont.system

    subscript(overrides mode: ThemeMode) -> ThemeColors {
        get { mode == .light ? light : dark }
        set { if mode == .light { light = newValue } else { dark = newValue } }
    }

    subscript(mode: ThemeMode) -> ThemeColors {
        var colors = self[overrides: mode]
        let base = preset.colors(in: mode)
        let standard = NewDesign.shows(.colors) ? DesignPalette.standard(in: mode) : nil
        colors.background = colors.background ?? base.background ?? standard?.main
        colors.text = colors.text ?? base.text ?? standard?.ink
        return colors
    }

    var selectedPreset: YardletAccentPreference? {
        light == ThemeColors() && dark == ThemeColors() ? preset : nil
    }

    static func read(_ data: Data?, legacy: YardletAccentPreference) -> Self {
        var theme = data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self(preset: legacy)
        if !YardletAccentPreference.allCases.contains(theme.preset) { theme.preset = .system }
        return theme
    }

    static func current(in defaults: UserDefaults = .yardlet) -> Self {
        let legacy = defaults.string(forKey: YardletPreferenceKeys.accent).flatMap(YardletAccentPreference.init(rawValue:)) ?? .system
        return read(defaults.data(forKey: key), legacy: legacy)
    }

    func persist(in defaults: UserDefaults) {
        if self == Self() {
            defaults.removeObject(forKey: YardletPreferenceKeys.accent)
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
            defaults.removeObject(forKey: YardletPreferenceKeys.accent)
        }
    }

    mutating func usePreset(_ newValue: YardletAccentPreference) {
        preset = newValue
        light = ThemeColors()
        dark = ThemeColors()
    }
}

struct ThemeContrastFailure: Equatable {
    let mode: ThemeMode
    let pair: String
    let measured: Float
    let required: Float

    var message: String {
        L10n.format("%@ · %@  %.2f:1 (minimum %.2f:1)", mode.title, pair, Double(measured), Double(required))
    }
}
