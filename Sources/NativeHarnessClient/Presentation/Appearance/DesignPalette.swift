import Foundation

struct DesignColor: Hashable, Sendable {
    let rgb: ThemeRGB
    var alpha = 1.0

    init(_ rgb: ThemeRGB, _ alpha: Double = 1) {
        self.rgb = rgb
        self.alpha = alpha
    }

    init(_ value: Int, _ alpha: Double = 1) {
        self.init(ThemeRGB(value: value), alpha)
    }

    func over(_ surface: ThemeRGB) -> ThemeRGB { surface.mixed(with: rgb, alpha) }
}

extension ThemeRGB {
    static let white = ThemeRGB(value: 0xFFFFFF)
    static let black = ThemeRGB(value: 0x000000)

    func mixed(with other: ThemeRGB, _ share: Double) -> ThemeRGB {
        func channel(_ shift: Int) -> UInt8 {
            let mine = Double(value >> shift & 255), theirs = Double(other.value >> shift & 255)
            return UInt8((mine + (theirs - mine) * min(max(share, 0), 1)).rounded())
        }
        return ThemeRGB(red: channel(16), green: channel(8), blue: channel(0))
    }

    var luminance: Double {
        func linear(_ shift: Int) -> Double {
            let channel = Double(value >> shift & 255) / 255
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }

    func contrast(with other: ThemeRGB) -> Double {
        let mine = luminance, theirs = other.luminance
        return (max(mine, theirs) + 0.05) / (min(mine, theirs) + 0.05)
    }

    func readable(on surfaces: [ThemeRGB], toward ink: ThemeRGB) -> ThemeRGB {
        (0...20).lazy.map { self.mixed(with: ink, Double($0) / 20) }
            .first { color in surfaces.allSatisfy { color.contrast(with: $0) >= 4.5 } } ?? ink
    }
}

struct DesignSignals: Hashable, Sendable {
    var ok, warn, bad, keyword, name: ThemeRGB

    static let light = DesignSignals(ok: ThemeRGB(value: 0x19663A), warn: ThemeRGB(value: 0x875100),
                                     bad: ThemeRGB(value: 0xA62E24), keyword: ThemeRGB(value: 0x6D3F9E),
                                     name: ThemeRGB(value: 0x235F98))
    static let dark = DesignSignals(ok: ThemeRGB(value: 0x8CD9A7), warn: ThemeRGB(value: 0xEBBD80),
                                    bad: ThemeRGB(value: 0xFCC0B9), keyword: ThemeRGB(value: 0xC9B3F0),
                                    name: ThemeRGB(value: 0x93C0EA))
}

struct DesignPalette: Hashable, Sendable {
    let dark: Bool
    let side, main, card, ink: ThemeRGB
    var sub, accent, onAccent: ThemeRGB
    var signals: DesignSignals

    private init(dark: Bool, side: Int, main: Int, card: Int, ink: Int, sub: Int, accent: Int, onAccent: Int) {
        self.dark = dark
        self.side = ThemeRGB(value: side)
        self.main = ThemeRGB(value: main)
        self.card = ThemeRGB(value: card)
        self.ink = ThemeRGB(value: ink)
        self.sub = ThemeRGB(value: sub)
        self.accent = ThemeRGB(value: accent)
        self.onAccent = ThemeRGB(value: onAccent)
        signals = dark ? .dark : .light
    }

    static let porcelain = DesignPalette(dark: false, side: 0xF0F1F2, main: 0xFFFFFF, card: 0xF4F5F6, ink: 0x16181A,
                                         sub: 0x5E6366, accent: 0x1C1E20, onAccent: 0xFFFFFF)
    static let moss = DesignPalette(dark: false, side: 0xE4E9E2, main: 0xF7F9F6, card: 0xECF0EA, ink: 0x1A201B,
                                    sub: 0x566057, accent: 0x3C5A45, onAccent: 0xFFFFFF)
    static let slate = DesignPalette(dark: false, side: 0xE1E6EB, main: 0xF6F8FA, card: 0xEAEEF2, ink: 0x161B21,
                                     sub: 0x54606C, accent: 0x2F4F6E, onAccent: 0xFFFFFF)
    static let plum = DesignPalette(dark: false, side: 0xEDE5E8, main: 0xFBF8F9, card: 0xF3EDEF, ink: 0x211A1D,
                                    sub: 0x6A5A60, accent: 0x7A2E48, onAccent: 0xFFFFFF)
    static let ink = DesignPalette(dark: true, side: 0x17181A, main: 0x1E1F22, card: 0x282A2D, ink: 0xECEDEE,
                                   sub: 0xB9BDC2, accent: 0xE6E7E9, onAccent: 0x17181A)
    static let abyss = DesignPalette(dark: true, side: 0x0F1D20, main: 0x152629, card: 0x1E3236, ink: 0xE7EFEE,
                                     sub: 0xB2C5C5, accent: 0x8CC4BE, onAccent: 0x0F1D20)
    static let blackPlum = DesignPalette(dark: true, side: 0x1E1418, main: 0x271B20, card: 0x34262C, ink: 0xF1E9EC,
                                         sub: 0xCBB9C0, accent: 0xDDA3B6, onAccent: 0x1E1418)

    static func standard(in mode: ThemeMode) -> DesignPalette { mode == .light ? porcelain : ink }

    init(background: ThemeRGB, text: ThemeRGB, accent: ThemeRGB) {
        dark = text.luminance > background.luminance
        main = background
        ink = text
        side = dark ? background.mixed(with: .black, 0.23) : background.mixed(with: text, 0.06)
        card = background.mixed(with: text, dark ? 0.05 : 0.045)
        sub = text.mixed(with: background, dark ? 0.25 : 0.31)
        self.accent = accent
        onAccent = Self.foreground(on: accent)
        signals = dark ? .dark : .light

        let skin = DesignSkin(palette: self)
        let surfaces = [main, card, skin.raised.rgb, skin.glassSurface]
        let filled = surfaces.map(skin.fill.over)
        let changed = [card, skin.glassSurface].map { skin.well.over($0) } + [card]
        let added = changed.map(skin.addFill.over), removed = changed.map(skin.delFill.over)
        sub = sub.readable(on: surfaces + filled + added + removed + [side, skin.hover.over(side)], toward: ink)
        signals.ok = signals.ok.readable(on: surfaces + added, toward: ink)
        signals.warn = signals.warn.readable(on: surfaces, toward: ink)
        signals.bad = signals.bad.readable(on: surfaces + filled + removed, toward: ink)
        signals.keyword = signals.keyword.readable(on: surfaces, toward: ink)
        signals.name = signals.name.readable(on: surfaces, toward: ink)
    }

    static func foreground(on accent: ThemeRGB) -> ThemeRGB { accent.luminance > 0.179 ? .black : .white }

    func accented(_ color: ThemeRGB?) -> DesignPalette {
        guard let color, color != accent else { return self }
        var palette = self
        palette.accent = color
        palette.onAccent = Self.foreground(on: color)
        return palette
    }
}

struct DesignSkin: Hashable, Sendable {
    let palette: DesignPalette
    var strong = false
    var glass = false

    private var dark: Bool { palette.dark }
    private var ink: ThemeRGB { palette.ink }

    var side: DesignColor { DesignColor(palette.side) }
    var main: DesignColor { DesignColor(palette.main) }
    var card: DesignColor { DesignColor(palette.card) }
    var raised: DesignColor { DesignColor(dark ? palette.card.mixed(with: ink, 0.06) : .white) }
    var lifted: DesignColor { DesignColor(dark ? palette.card.mixed(with: ink, 0.22) : .white) }
    var text: DesignColor { DesignColor(ink) }
    var text2: DesignColor { DesignColor(palette.sub.mixed(with: ink, strong ? 0.6 : glass && dark ? 0.4 : 0)) }
    var well: DesignColor { dark ? DesignColor(.black, 0.24) : DesignColor(ink, 0.055) }
    var accent: DesignColor { DesignColor(palette.accent) }
    var onAccent: DesignColor { DesignColor(palette.onAccent) }
    var subtle: DesignColor { DesignColor(ink, dark ? 0.045 : 0.035) }
    var hover: DesignColor { DesignColor(ink, dark ? 0.06 : 0.045) }
    var fill: DesignColor { DesignColor(ink, dark ? 0.11 : 0.07) }
    var fillHover: DesignColor { DesignColor(ink, dark ? 0.17 : 0.115) }
    var line: DesignColor { DesignColor(ink, strong ? 0.34 : dark ? 0.1 : 0.085) }
    var edge: DesignColor { DesignColor(ink, strong ? 0.5 : dark ? 0.16 : 0.13) }
    var ok: DesignColor { DesignColor(palette.signals.ok) }
    var warn: DesignColor { DesignColor(palette.signals.warn) }
    var bad: DesignColor { DesignColor(palette.signals.bad) }
    var addFill: DesignColor { dark ? DesignColor(0x6EC88C, 0.13) : DesignColor(0x288C50, 0.1) }
    var delFill: DesignColor { dark ? DesignColor(0xF0786E, 0.14) : DesignColor(0xBE3C32, 0.08) }
    var keyword: DesignColor { DesignColor(palette.signals.keyword) }
    var name: DesignColor { DesignColor(palette.signals.name) }

    var glassSurface: ThemeRGB {
        dark ? palette.card.mixed(with: .white, 0.1) : ThemeRGB(value: 0xFDFDFD)
    }
}

extension ColorTheme {
    func designPalette(in mode: ThemeMode, systemAccent: ThemeRGB? = nil) -> DesignPalette {
        let chosen = self[overrides: mode], own = preset.colors(in: mode)
        var base = preset.designPalette(in: mode) ?? .standard(in: mode)
        if !YardletAccentPreference.newDesignCases.contains(preset), let background = own.background, let text = own.text {
            base = DesignPalette(background: background, text: text, accent: own.accent ?? base.accent)
        }
        let accent = chosen.accent ?? own.accent ?? (base == .standard(in: mode) ? systemAccent : nil)
        guard chosen.background != nil || chosen.text != nil else { return base.accented(accent) }
        return DesignPalette(background: chosen.background ?? base.main, text: chosen.text ?? base.ink,
                             accent: accent ?? base.accent)
    }

    func designFailures(systemAccent: (ThemeMode) -> ThemeRGB?) -> [ThemeContrastFailure] {
        ThemeMode.allCases.flatMap { mode -> [ThemeContrastFailure] in
            guard self[overrides: mode] != ThemeColors() else { return [] }
            let skin = DesignSkin(palette: designPalette(in: mode, systemAccent: systemAccent(mode)))
            let surfaces = [skin.side, skin.main, skin.card, skin.raised, skin.lifted].map(\.rgb)
                + [skin.hover, skin.fill].map { $0.over(skin.side.rgb) } + [skin.fill.over(skin.main.rgb)]
            func check(_ pair: String, _ color: DesignColor, on surfaces: [ThemeRGB], _ required: Double) -> ThemeContrastFailure? {
                let measured = surfaces.map { color.rgb.contrast(with: $0) }.min() ?? 0
                guard measured < required else { return nil }
                return ThemeContrastFailure(mode: mode, pair: pair, measured: Float(measured), required: Float(required))
            }
            return [
                check(L10n.string("Text / background"), skin.text, on: surfaces, 4.5),
                check(L10n.string("Accent / background"), skin.accent, on: [skin.side, skin.main, skin.card].map(\.rgb), 3),
                check(L10n.string("Waiting line / background"), skin.warn, on: [skin.main.rgb], 3),
                check(L10n.string("Error / background"), skin.bad, on: [skin.main.rgb], 3),
                check(L10n.string("Diff addition / background"), skin.ok, on: [skin.addFill.over(skin.card.rgb)], 3),
                check(L10n.string("Diff removal / background"), skin.bad, on: [skin.delFill.over(skin.card.rgb)], 3),
            ].compactMap { $0 }
        }
    }
}
