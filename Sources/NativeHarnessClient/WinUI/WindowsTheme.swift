import Foundation
import UWP
import WinUI

@MainActor
enum WindowsTheme {

    static let contentWidth: Double = 768
    static let conversationInset: Double = 32
    static let conversationColumnWidth = contentWidth - 2 * conversationInset
    static let composerCornerRadius: Double = 14
    static let panelCornerRadius: Double = 12
    static let bodyFontSize: Double = 14
    static let proseBlockSpacing: Double = 15

    static let text = ThemeColor(light: .ink(0.85), dark: .paper(0.85))
    static let secondaryText = ThemeColor(light: .ink(0.50), dark: .paper(0.55))
    static let tertiaryText = ThemeColor(light: .ink(0.26), dark: .paper(0.25))
    static let separator = ThemeColor(light: .ink(0.095), dark: .paper(0.105))
    static let strongSeparator = ThemeColor(light: .ink(0.16), dark: .paper(0.18))
    static let subtleFill = ThemeColor(light: .ink(0.035), dark: .paper(0.035))
    static let selectedFill = ThemeColor(light: .ink(0.095), dark: .paper(0.095))
    static let hoverFill = ThemeColor(light: .ink(0.062), dark: .paper(0.062))
    static let elevated = ThemeColor(light: .gray(1), dark: .rgb(0.153, 0.157, 0.173))
    static let searchFill = ThemeColor(light: .rgba(1, 1, 1, 0.65), dark: .rgba(0.153, 0.157, 0.173, 0.65))
    static let input = ThemeColor(light: .gray(1), dark: .rgb(0.173, 0.176, 0.192))
    static let requestPanelFill = ThemeColor(light: .rgb(0.955, 0.955, 0.957), dark: .rgb(0.191, 0.195, 0.210))
    static let userBubbleFill = ThemeColor(light: .rgb(0.949, 0.953, 0.961), dark: .rgb(0.137, 0.145, 0.165))
    static let primaryActionFill = ThemeColor(light: .gray(0.20), dark: .gray(0.88))
    static let primaryActionForeground = ThemeColor(light: .gray(1), dark: .gray(0.12))
    static let accent = ThemeColor(light: .rgb(0.16, 0.36, 0.62), dark: .rgb(0.47, 0.65, 0.89))
    static let composerFocusBorder = ThemeColor(light: .rgba(0.16, 0.36, 0.62, 0.32),
                                                dark: .rgba(0.47, 0.65, 0.89, 0.38))
    static let composerFocusHalo = ThemeColor(light: .rgba(0.16, 0.36, 0.62, 0.07), dark: .rgba(0.47, 0.65, 0.89, 0.11))

    static func conversationColumn(_ element: FrameworkElement, inset: Double = 0, top: Double = 0, bottom: Double = 0) {
        element.maxWidth = conversationColumnWidth - 2 * inset
        element.horizontalAlignment = .stretch
        element.margin = Thickness(left: conversationInset + inset, top: top, right: conversationInset + inset,
                                   bottom: bottom)
    }

    fileprivate static var colors: [ThemeColor] = []
    private(set) static var isDark = false
    static var onChange: (@MainActor () -> Void)?

    private static var systemColors: UWP.UISettings?

    static func followSystemAccent() {
        guard systemColors == nil else { return }
        let settings = UWP.UISettings()
        systemColors = settings
        applySystemAccent(settings)
        settings.colorValuesChanged.addHandler { @Sendable _, _ in
            Task { @MainActor in
                guard let settings = WindowsTheme.systemColors else { return }
                WindowsTheme.applySystemAccent(settings)
            }
        }
    }

    private static func applySystemAccent(_ settings: UWP.UISettings) {
        guard let light = try? settings.getColorValue(.accentDark1),
              let dark = try? settings.getColorValue(.accentLight2) else { return }
        accent.change(light: light, dark: dark)
        composerFocusBorder.change(light: UWP.Color(a: 82, r: light.r, g: light.g, b: light.b),
                                   dark: UWP.Color(a: 97, r: dark.r, g: dark.g, b: dark.b))
        composerFocusHalo.change(light: UWP.Color(a: 18, r: light.r, g: light.g, b: light.b),
                                 dark: UWP.Color(a: 28, r: dark.r, g: dark.g, b: dark.b))
        QAEventLog.shared.write("accent: #\(String(format: "%02X%02X%02X", light.r, light.g, light.b))")
    }

    static func follow(_ root: FrameworkElement) {
        followSystemAccent()
        requestedRoots.removeAll { $0.root == nil }
        let requested = RequestedRoot()
        requested.root = root
        requestedRoots.append(requested)
        request(root)
        root.actualThemeChanged.addHandler { sender, _ in
            guard let sender else { return }
            WindowsTheme.apply(dark: sender.actualTheme == .dark)
        }
        root.loaded.addHandler { sender, _ in
            guard let root = sender as? FrameworkElement else { return }
            WindowsTheme.apply(dark: root.actualTheme == .dark)
        }
        apply(dark: root.actualTheme == .dark)
    }

    private static var requestedRoots: [RequestedRoot] = []

    static var preference: YardletAppearancePreference {
        UserDefaults.yardlet.string(forKey: YardletPreferenceKeys.appearance)
            .flatMap(YardletAppearancePreference.init(rawValue:)) ?? .system
    }

    static func choose(_ preference: YardletAppearancePreference) {
        guard preference != self.preference else { return }
        if preference == .system {
            UserDefaults.yardlet.removeObject(forKey: YardletPreferenceKeys.appearance)
        } else {
            UserDefaults.yardlet.set(preference.rawValue, forKey: YardletPreferenceKeys.appearance)
        }
        QAEventLog.shared.write("theme preference: \(preference.rawValue)")
        for requested in requestedRoots { requested.root.map(request) }
    }

    private static func request(_ root: FrameworkElement) {
        let theme: ElementTheme = switch preference {
        case .system: .default
        case .light: .light
        case .dark: .dark
        }
        if root.requestedTheme != theme { root.requestedTheme = theme }
    }

    private static func apply(dark: Bool) {
        isDark = dark
        for color in colors { color.apply(dark: dark) }
        onChange?()
        QAEventLog.shared.write("theme: \(dark ? "dark" : "light")")
    }
}

@MainActor
private final class RequestedRoot {
    weak var root: FrameworkElement?
}

@MainActor
final class ThemeColor {
    let brush: SolidColorBrush
    private var light: UWP.Color
    private var dark: UWP.Color

    init(light: UWP.Color, dark: UWP.Color) {
        self.light = light
        self.dark = dark
        brush = SolidColorBrush(WindowsTheme.isDark ? dark : light)
        WindowsTheme.colors.append(self)
    }

    var color: UWP.Color { WindowsTheme.isDark ? dark : light }

    fileprivate func change(light: UWP.Color, dark: UWP.Color) {
        self.light = light
        self.dark = dark
        apply(dark: WindowsTheme.isDark)
    }

    fileprivate func apply(dark isDark: Bool) {
        brush.color = isDark ? dark : light
    }
}

extension UWP.Color {
    static func ink(_ alpha: Double) -> UWP.Color { UWP.Color(a: byte(alpha), r: 0, g: 0, b: 0) }
    static func paper(_ alpha: Double) -> UWP.Color { UWP.Color(a: byte(alpha), r: 255, g: 255, b: 255) }
    static func gray(_ white: Double) -> UWP.Color {
        UWP.Color(a: 255, r: byte(white), g: byte(white), b: byte(white))
    }
    static func rgb(_ red: Double, _ green: Double, _ blue: Double) -> UWP.Color {
        UWP.Color(a: 255, r: byte(red), g: byte(green), b: byte(blue))
    }
    static func rgba(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double) -> UWP.Color {
        UWP.Color(a: byte(alpha), r: byte(red), g: byte(green), b: byte(blue))
    }

    private static func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
}
