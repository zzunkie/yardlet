import Foundation

@MainActor
enum ColorThemeSettings {
    static let preset: YardletSetting = {
        let preset = YardletSetting.accent
        return YardletSetting(id: preset.id, section: .appearance, title: preset.title, values: preset.values,
            storage: .app(read: { ColorTheme.current(in: $0.defaults).selectedPreset?.rawValue ?? "custom" },
                          write: { context, raw in
                guard let preset = YardletAccentPreference(rawValue: raw) else { return L10n.string("Unknown color preset") }
                var theme = ColorTheme.current(in: context.defaults)
                theme.usePreset(preset)
                return save(theme, in: context.defaults)
            }), keywords: preset.keywords)
    }()

    static func font(_ choices: [InterfaceFont]) -> YardletSetting {
        YardletSetting(id: "ui_font", section: .appearance, title: L10n.string("Interface font"),
            values: .choices(choices.map { .init(value: $0.rawValue, title: $0.title) }),
            storage: .app(read: {
                let font = ColorTheme.current(in: $0.defaults).font
                return (choices.contains(font) ? font : .system).rawValue
            }, write: { context, raw in
                guard let font = InterfaceFont(rawValue: raw), choices.contains(font) else {
                    return L10n.string("Unknown font")
                }
                var theme = ColorTheme.current(in: context.defaults)
                theme.font = font
                return save(theme, in: context.defaults)
            }), keywords: "font, typeface, serif")
    }

    static let colors: [YardletSetting] = ThemeMode.allCases.flatMap { mode in
        ThemeField.allCases.map { field in
            YardletSetting(id: "\(mode.rawValue)_\(field.rawValue)_color", section: .appearance,
                title: L10n.format("%@ · %@", mode.title, field.title),
                detail: L10n.string("An sRGB color in #RRGGBB format, or default."), values: .color,
                storage: .app(read: { ColorTheme.current(in: $0.defaults)[overrides: mode][keyPath: field.key]?.hex ?? "default" },
                    write: { context, raw in
                        guard raw == "default" || ThemeRGB(raw) != nil else { return L10n.string("Use #RRGGBB or default.") }
                        var theme = ColorTheme.current(in: context.defaults)
                        theme[overrides: mode][keyPath: field.key] = ThemeRGB(raw)
                        return save(theme, in: context.defaults)
                    }), keywords: "theme color, custom color")
        }
    }

    static func save(_ theme: ColorTheme, in defaults: UserDefaults) -> String? {
        let failures = PlatformAppearanceSettings.failures(for: theme)
        guard failures.isEmpty else { return failures.map(\.message).joined(separator: "\n") }
        theme.persist(in: defaults)
        return nil
    }
}
