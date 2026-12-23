import SwiftUI

enum PlatformAppearanceSettings {
    static func accent(in defaults: UserDefaults) -> YardletAccentPreference {
        ColorTheme.current(in: defaults).preset
    }

    @MainActor static let all: [YardletSetting] = {
        let font = YardletSetting(id: "ui_font", section: .appearance, title: L10n.string("Interface font"),
            values: .choices(InterfaceFont.allCases.map { .init(value: $0.rawValue, title: $0.title) }),
            storage: .app(read: { ColorTheme.current(in: $0.defaults).font.rawValue }, write: { context, raw in
                guard let font = InterfaceFont(rawValue: raw) else { return L10n.string("Unknown font") }
                var theme = ColorTheme.current(in: context.defaults)
                theme.font = font
                return ColorThemeSettings.save(theme, in: context.defaults)
            }), keywords: "font, typeface, serif")
        return [.theme, ColorThemeSettings.preset, .interfaceSize, font, .codeFontSize] + ColorThemeSettings.colors
    }()

    static func failures(for theme: ColorTheme) -> [ThemeContrastFailure] {
        ThemeContrast.failures(for: theme)
    }
}
