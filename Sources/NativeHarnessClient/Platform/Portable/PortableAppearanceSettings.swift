import Foundation

enum PlatformAppearanceSettings {
    @MainActor static var all: [YardletSetting] { [.theme, .interfaceSize, .codeFontSize] }

    static func accent(in defaults: UserDefaults) -> YardletAccentPreference {
        ColorTheme.current(in: defaults).preset
    }

    static func failures(for theme: ColorTheme) -> [ThemeContrastFailure] { [] }
}
