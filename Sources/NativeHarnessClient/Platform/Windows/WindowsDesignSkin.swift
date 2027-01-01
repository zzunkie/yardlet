import Foundation

@dynamicMemberLookup
struct WindowsDesignSkin: Equatable {
    static let showsMica = false

    static func systemAccent(for theme: ColorTheme, _ system: ThemeRGB) -> ThemeRGB? {
        theme.preset == .windowsAccent ? system : nil
    }

    let skin: DesignSkin
    let text2: DesignColor
    let ok: DesignColor
    let warn: DesignColor
    let bad: DesignColor
    let keyword: DesignColor
    let name: DesignColor
    let accentText: DesignColor
    let selection: DesignColor

    init(_ theme: ColorTheme, mode: ThemeMode, system: WindowsThemeAccent) {
        let accent = Self.systemAccent(for: theme, system[mode].rgb)
        self.init(DesignSkin(palette: theme.designPalette(in: mode, systemAccent: accent)))
    }

    init(_ skin: DesignSkin) {
        self.skin = skin
        let grounds = Self.grounds(of: skin), ink = skin.text.rgb
        func tinted(_ colors: [DesignColor]) -> [ThemeRGB] {
            Self.surfaces(of: skin).flatMap { surface in
                colors.map { DesignColor($0.rgb, Self.strongestTint).over(surface) }
            }
        }
        func words(_ color: DesignColor) -> DesignColor {
            let first = color.rgb.readable(on: grounds + tinted([color]), toward: ink)
            return DesignColor(first.readable(on: grounds + tinted([color, DesignColor(first)]), toward: ink))
        }
        let changed = [skin.addFill, skin.delFill].map { $0.over(skin.card.rgb) }
        let ok = words(skin.ok), warn = words(skin.warn), bad = words(skin.bad)
        text2 = DesignColor(skin.text2.rgb.readable(on: grounds + changed + tinted([ok, warn, bad]), toward: ink))
        self.ok = ok
        self.warn = warn
        self.bad = bad
        keyword = words(skin.keyword)
        name = words(skin.name)
        let reads = Self.accentGrounds(of: skin).allSatisfy { skin.accent.rgb.contrast(with: $0) >= 4.5 }
        accentText = reads ? skin.accent : skin.text
        selection = DesignColor(skin.accent.rgb.readable(on: [.white], toward: .black))
    }

    subscript(dynamicMember role: KeyPath<DesignSkin, DesignColor>) -> DesignColor { skin[keyPath: role] }

    var ground: DesignColor { Self.showsMica ? DesignColor(skin.side.rgb, 0) : skin.side }
    var page: DesignColor { Self.showsMica ? DesignColor(skin.main.rgb, 0.5) : skin.main }
    var request: DesignColor { DesignColor(skin.hover.over(skin.main.rgb)) }
    var block: DesignColor { DesignColor(skin.subtle.over(skin.main.rgb)) }
    var focus: DesignColor { DesignColor(skin.text.rgb, skin.strong ? 0.9 : 0.6) }

    func accentShade(light: Double, dark: Double) -> DesignColor {
        DesignColor(skin.accent.rgb, skin.palette.dark ? dark : light)
    }

    static let strongestTint = 0.12

    static func surfaces(of skin: DesignSkin) -> [ThemeRGB] { [skin.side, skin.main, skin.card, skin.raised].map(\.rgb) }

    static func accentGrounds(of skin: DesignSkin) -> [ThemeRGB] {
        surfaces(of: skin) + [skin.side, skin.main].flatMap { [skin.hover.over($0.rgb), skin.fill.over($0.rgb)] }
    }

    static func grounds(of skin: DesignSkin) -> [ThemeRGB] {
        surfaces(of: skin).flatMap { [$0, skin.hover.over($0), skin.fill.over($0)] }
    }
}

struct WindowsDesignSkins: Equatable {
    let light: WindowsDesignSkin
    let dark: WindowsDesignSkin

    init(_ theme: ColorTheme, system: WindowsThemeAccent) {
        light = WindowsDesignSkin(theme, mode: .light, system: system)
        dark = WindowsDesignSkin(theme, mode: .dark, system: system)
    }

    static func shown(_ theme: ColorTheme, system: WindowsThemeAccent) -> WindowsDesignSkins? {
        NewDesign.shows(.colors) ? WindowsDesignSkins(theme, system: system) : nil
    }

    subscript(mode: ThemeMode) -> WindowsDesignSkin { mode == .light ? light : dark }
}

extension ThemeTone {
    init(_ color: DesignColor) { self = ThemeTone(color.rgb).with(alpha: color.alpha) }
}

extension YardletAccentPreference {
    func windowsSwatchPalette(in mode: ThemeMode, system: WindowsThemeAccent) -> DesignPalette {
        var palette = swatchPalette(in: mode), theme = ColorTheme()
        theme.usePreset(self)
        if let accent = WindowsDesignSkin.systemAccent(for: theme, system[mode].rgb) { palette.accent = accent }
        return palette
    }
}
