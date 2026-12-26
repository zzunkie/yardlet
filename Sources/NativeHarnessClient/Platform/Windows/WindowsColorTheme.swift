import Foundation

struct ThemeTone: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha = 1.0

    static let white = ThemeTone(red: 1, green: 1, blue: 1)
    static let black = ThemeTone(red: 0, green: 0, blue: 0)

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(_ color: ThemeRGB) {
        self.init(red: Double(color.value >> 16) / 255, green: Double(color.value >> 8 & 255) / 255,
                  blue: Double(color.value & 255) / 255)
    }

    var rgb: ThemeRGB {
        func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
        return ThemeRGB(red: byte(red), green: byte(green), blue: byte(blue))
    }

    func with(alpha: Double) -> ThemeTone {
        ThemeTone(red: red, green: green, blue: blue, alpha: alpha)
    }

    func over(_ surface: ThemeTone, opacity: Double = 1) -> ThemeTone {
        let share = alpha * opacity
        func mixed(_ front: Double, _ back: Double) -> Double { front * share + back * (1 - share) }
        return ThemeTone(red: mixed(red, surface.red), green: mixed(green, surface.green), blue: mixed(blue, surface.blue))
    }

    var luminance: Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func readable(on surface: ThemeTone, toward text: ThemeTone, ratio: Double = 4.5) -> ThemeTone {
        let steps = (0...10).lazy.map { text.with(alpha: Double($0) / 10).over(self) }
        return steps.first { $0.contrast(with: surface) >= ratio } ?? text
    }

    func contrast(with other: ThemeTone) -> Double {
        let mine = luminance, theirs = other.luminance
        return (max(mine, theirs) + 0.05) / (min(mine, theirs) + 0.05)
    }
}

enum WindowsThemeSurface: CaseIterable {
    case canvas, sidebar, innerRail, elevated, input, panel, bubble

    func native(in mode: ThemeMode) -> ThemeTone {
        switch (self, mode) {
        case (.canvas, .light): ThemeTone(red: 0.988, green: 0.988, blue: 0.990)
        case (.canvas, .dark): ThemeTone(red: 0.098, green: 0.100, blue: 0.108)
        case (.sidebar, .light): ThemeTone(red: 0.957, green: 0.961, blue: 0.969)
        case (.sidebar, .dark): ThemeTone(red: 0.125, green: 0.129, blue: 0.141)
        case (.innerRail, .light): ThemeTone(red: 0.973, green: 0.973, blue: 0.976)
        case (.innerRail, .dark): ThemeTone(red: 0.078, green: 0.082, blue: 0.094)
        case (.elevated, .light), (.input, .light): .white
        case (.elevated, .dark): ThemeTone(red: 0.153, green: 0.157, blue: 0.173)
        case (.input, .dark): ThemeTone(red: 0.173, green: 0.176, blue: 0.192)
        case (.panel, .light): ThemeTone(red: 0.955, green: 0.955, blue: 0.957)
        case (.panel, .dark): ThemeTone(red: 0.191, green: 0.195, blue: 0.210)
        case (.bubble, .light): ThemeTone(red: 0.949, green: 0.953, blue: 0.961)
        case (.bubble, .dark): ThemeTone(red: 0.137, green: 0.145, blue: 0.165)
        }
    }
}

struct WindowsThemeAccent: Equatable, Sendable {
    var light: ThemeTone
    var dark: ThemeTone

    static let standard = WindowsThemeAccent(light: ThemeTone(red: 0.16, green: 0.36, blue: 0.62),
                                             dark: ThemeTone(red: 0.47, green: 0.65, blue: 0.89))

    subscript(mode: ThemeMode) -> ThemeTone { mode == .light ? light : dark }
}

struct WindowsColorTheme: Equatable {
    struct Tones: Equatable {
        let accent: ThemeTone
        let accentText: ThemeTone
        let onAccent: ThemeTone
        let text: ThemeTone?
        let background: ThemeTone?
        private let surfaces: [WindowsThemeSurface: ThemeTone]

        init(_ theme: ColorTheme, mode: ThemeMode, system: WindowsThemeAccent) {
            let colors = theme[mode]
            let chosen = theme[overrides: mode].accent ?? theme.preset.colors(in: mode).accent
            let accent = chosen.map(ThemeTone.init) ?? system[mode]
            let background = colors.background.map(ThemeTone.init)
            let surfaces = Dictionary(uniqueKeysWithValues: WindowsThemeSurface.allCases.map {
                ($0, Self.shifted($0.native(in: mode), onto: background, in: mode))
            })
            let text = colors.text.map(ThemeTone.init)
            self.accent = accent
            self.background = background
            self.text = text
            self.surfaces = surfaces
            onAccent = accent.luminance > 0.179 ? .black : .white
            let reads = chosen == nil || surfaces.values.allSatisfy { accent.contrast(with: $0) >= 4.5 }
            accentText = reads ? accent : text ?? (mode == .light ? ThemeTone.black : ThemeTone.white).with(alpha: 0.85)
        }

        subscript(surface: WindowsThemeSurface) -> ThemeTone { surfaces[surface] ?? .white }

        private static func shifted(_ surface: ThemeTone, onto background: ThemeTone?, in mode: ThemeMode) -> ThemeTone {
            guard let background else { return surface }
            let canvas = WindowsThemeSurface.canvas.native(in: mode)
            func moved(_ chosen: Double, _ own: Double, _ base: Double) -> Double { min(max(chosen + own - base, 0), 1) }
            return ThemeTone(red: moved(background.red, surface.red, canvas.red),
                             green: moved(background.green, surface.green, canvas.green),
                             blue: moved(background.blue, surface.blue, canvas.blue))
        }
    }

    let light: Tones
    let dark: Tones

    init(_ theme: ColorTheme, system: WindowsThemeAccent) {
        light = Tones(theme, mode: .light, system: system)
        dark = Tones(theme, mode: .dark, system: system)
    }

    subscript(mode: ThemeMode) -> Tones { mode == .light ? light : dark }
}

extension WindowsColorTheme {
    private static let hover = 0.062
    private static let selected = 0.095
    private static let addition = (light: ThemeTone(red: 0.157, green: 0.804, blue: 0.255),
                                   dark: ThemeTone(red: 0.196, green: 0.843, blue: 0.294))
    private static let removal = (light: ThemeTone(red: 1, green: 0.231, blue: 0.188),
                                  dark: ThemeTone(red: 1, green: 0.271, blue: 0.227))
    private static let waiting = (light: ThemeTone(red: 0.780, green: 0.361, blue: 0),
                                  dark: ThemeTone(red: 1, green: 0.624, blue: 0.039))
    private static let lineTint = 0.1

    static func failures(for theme: ColorTheme, system: WindowsThemeAccent) -> [ThemeContrastFailure] {
        let chosen = WindowsColorTheme(theme, system: system), original = WindowsColorTheme(ColorTheme(), system: system)
        return ThemeMode.allCases.flatMap { mode -> [ThemeContrastFailure] in
            guard theme[mode] != ThemeColors() || theme.preset.colors(in: mode) != ThemeColors() else { return [] }
            let tones = chosen[mode], native = original[mode]
            let ink: ThemeTone = mode == .light ? .black : .white
            let text = tones.text ?? ink.with(alpha: 0.85)
            let surfaces = WindowsThemeSurface.allCases.map { tones[$0] } + [
                ink.over(tones[.sidebar], opacity: hover), ink.over(tones[.sidebar], opacity: selected),
                ink.over(tones[.canvas], opacity: selected)
            ]
            var failures: [ThemeContrastFailure] = []
            func check(_ pair: String, _ measured: Double, _ required: Double) {
                guard measured + 0.00001 < required else { return }
                failures.append(ThemeContrastFailure(mode: mode, pair: pair, measured: Float(measured), required: Float(required)))
            }
            func least(_ tone: ThemeTone) -> Double { surfaces.map { tone.over($0).contrast(with: $0) }.min() ?? 0 }
            func signal(_ pair: (light: ThemeTone, dark: ThemeTone)) -> ThemeTone { mode == .light ? pair.light : pair.dark }
            check(L10n.string("Text / background"), least(text), 4.5)
            check(L10n.string("Accent / background"), least(tones.accent), 3)
            for (label, color) in [(L10n.string("Waiting line / background"), signal(waiting)),
                                   (L10n.string("Error / background"), signal(removal))] {
                check(label, color.contrast(with: tones[.canvas]), min(3, color.contrast(with: native[.canvas])))
            }
            for (label, color) in [(L10n.string("Diff addition / background"), signal(addition)),
                                   (L10n.string("Diff removal / background"), signal(removal))] {
                func row(_ tones: Tones) -> Double { color.contrast(with: color.over(tones[.elevated], opacity: lineTint)) }
                check(label, row(tones), min(3, row(native)))
            }
            return failures
        }
    }
}
