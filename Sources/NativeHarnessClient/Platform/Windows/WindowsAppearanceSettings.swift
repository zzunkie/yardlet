import Foundation

enum PlatformAppearanceSettings {
    @MainActor static let all: [YardletSetting] = [
        .theme, ColorThemeSettings.preset, .interfaceSize, font, .codeFontSize
    ] + ColorThemeSettings.colors

    @MainActor static let font = ColorThemeSettings.font(InterfaceFont.onWindows)

    static func accent(in defaults: UserDefaults) -> YardletAccentPreference {
        ColorTheme.current(in: defaults).preset
    }

    @MainActor static var systemAccent = WindowsThemeAccent.standard

    @MainActor static func failures(for theme: ColorTheme) -> [ThemeContrastFailure] {
        WindowsColorTheme.failures(for: theme, system: systemAccent)
    }
}
