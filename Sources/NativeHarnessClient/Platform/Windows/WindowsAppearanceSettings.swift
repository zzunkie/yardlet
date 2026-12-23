import Foundation

enum PlatformAppearanceSettings {
    @MainActor static let all: [YardletSetting] = [
        .theme, ColorThemeSettings.preset, .interfaceSize, .codeFontSize
    ] + ColorThemeSettings.colors

    static func accent(in defaults: UserDefaults) -> YardletAccentPreference {
        ColorTheme.current(in: defaults).preset
    }

    @MainActor static var systemAccent = WindowsThemeAccent.standard

    @MainActor static func failures(for theme: ColorTheme) -> [ThemeContrastFailure] {
        WindowsColorTheme.failures(for: theme, system: systemAccent)
    }
}
