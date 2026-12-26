import SwiftUI

enum PlatformAppearanceSettings {
    static func accent(in defaults: UserDefaults) -> YardletAccentPreference {
        ColorTheme.current(in: defaults).preset
    }

    @MainActor static let all: [YardletSetting] = [
        .theme, ColorThemeSettings.preset, .interfaceSize, font, .codeFontSize
    ] + ColorThemeSettings.colors

    @MainActor static let font = ColorThemeSettings.font(InterfaceFont.allCases)

    static func failures(for theme: ColorTheme) -> [ThemeContrastFailure] {
        ThemeContrast.failures(for: theme)
    }
}
