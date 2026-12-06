import AppKit
import os
import SwiftUI

struct ThemeResolution {
    let surfaces: [Color.Resolved]
    let accent: Color.Resolved
    let accentText: Color.Resolved
    let onAccent: Color.Resolved
    let accentButtonFill: Color.Resolved
    let onAccentButton: Color.Resolved

    subscript(surface: ThemeSurface) -> Color.Resolved {
        surfaces[ThemeSurface.allCases.firstIndex(of: surface)!]
    }

    init(in environment: EnvironmentValues) {
        let mode = ThemeMode(environment.colorScheme)
        let theme = environment.yardletColorTheme
        surfaces = ThemeSurface.allCases.map { $0.resolveUncached(in: environment) }
        if theme[mode] != ThemeColors() {
            let accent = theme[overrides: mode].accent?.resolved
                ?? Color(nsColor: theme.accent(in: mode)).resolve(in: environment)
            self.accent = accent
            accentText = ThemeContrast.accentReadsAsText(accent, over: surfaces) ? accent
                : theme[mode].text?.resolved ?? Color.primary.resolve(in: environment)
            onAccent = (ThemeContrast.luminance(accent) > 0.179 ? Color.black : .white).resolve(in: environment)
            (accentButtonFill, onAccentButton) = ThemeContrast.accentButtonColors(for: accent, in: environment)
        } else {
            let accent = Color(nsColor: ParityTheme.accentColor(for: theme.preset)).resolve(in: environment)
            self.accent = accent
            accentText = Color(nsColor: ParityTheme.linkTextColor(for: theme.preset)).resolve(in: environment)
            onAccent = Color(nsColor: ParityTheme.foregroundOnAccent(for: theme.preset)).resolve(in: environment)
            (accentButtonFill, onAccentButton) = ThemeContrast.accentButtonColors(for: accent, in: environment)
        }
    }

    static func current(in environment: EnvironmentValues) -> ThemeResolution {
        _ = observing
        var theme = environment.yardletColorTheme
        theme.font = .system
        let key = Key(theme: theme, scheme: environment.colorScheme, contrast: environment.colorSchemeContrast)
        let (generation, kept) = cache.withLock { ($0.generation, $0.entries[key]) }
        if let kept { return kept }
        let made = ThemeResolution(in: environment)
        cache.withLock { cache in
            guard cache.generation == generation else { return }
            if cache.entries.count >= capacity { cache.entries.removeAll() }
            cache.entries[key] = made
            cache.made += 1
        }
        return made
    }

    static func invalidate() {
        cache.withLock { cache in
            cache.generation &+= 1
            cache.entries.removeAll()
        }
    }

    static var madeCount: Int { cache.withLock(\.made) }

    private struct Key: Hashable {
        let theme: MacColorTheme
        let scheme: ColorScheme
        let contrast: ColorSchemeContrast
    }

    private struct Cache {
        var generation: UInt64 = 0
        var entries: [Key: ThemeResolution] = [:]
        var made = 0
    }

    private static let capacity = 16
    private static let cache = OSAllocatedUnfairLock(initialState: Cache())

    private static let observing: Void = {
        NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: nil) { _ in invalidate() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: nil) { _ in
                invalidate()
            }
    }()
}
