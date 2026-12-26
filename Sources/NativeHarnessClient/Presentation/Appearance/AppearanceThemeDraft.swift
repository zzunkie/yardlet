import Foundation
import Observation

@MainActor @Observable
final class AppearanceThemeDraft {
    let defaults: UserDefaults
    var draft: ColorTheme
    private(set) var saved: ColorTheme
    private(set) var failures: [ThemeContrastFailure] = []

    init(defaults: UserDefaults = .yardlet) {
        self.defaults = defaults
        let initial = ColorTheme.current(in: defaults)
        saved = initial
        draft = initial
    }

    func refresh() {
        let latest = ColorTheme.current(in: defaults)
        guard latest != saved else { return }
        if draft.preset == saved.preset {
            draft.preset = latest.preset
            for mode in ThemeMode.allCases {
                for field in ThemeField.allCases {
                    let key = field.key
                    if draft[overrides: mode][keyPath: key] == saved[overrides: mode][keyPath: key] {
                        draft[overrides: mode][keyPath: key] = latest[overrides: mode][keyPath: key]
                    }
                }
            }
        }
        if draft.font == saved.font { draft.font = latest.font }
        saved = latest
    }

    func select(_ preset: YardletAccentPreference) {
        refresh()
        draft.usePreset(preset)
        failures = []
    }

    func set(_ color: ThemeRGB?, for field: ThemeField, in mode: ThemeMode) {
        draft[overrides: mode][keyPath: field.key] = color
        if !failures.isEmpty { failures = PlatformAppearanceSettings.failures(for: draft) }
    }

    func save() {
        refresh()
        failures = PlatformAppearanceSettings.failures(for: draft)
        guard failures.isEmpty else { return }
        draft.persist(in: defaults)
        saved = draft
    }

    func reset() {
        draft = ColorTheme()
        draft.persist(in: defaults)
        saved = draft
        failures = []
    }
}
