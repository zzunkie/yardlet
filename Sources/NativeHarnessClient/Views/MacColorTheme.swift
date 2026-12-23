import AppKit
import SwiftUI

extension ThemeRGB {
    init(_ resolved: Color.Resolved) {
        func byte(_ component: Float) -> UInt8 { UInt8((max(0, min(1, component)) * 255).rounded()) }
        self.init(red: byte(resolved.red), green: byte(resolved.green), blue: byte(resolved.blue))
    }

    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    var color: Color { Color(nsColor: nsColor) }
    var resolved: Color.Resolved {
        Color.Resolved(red: Float(CGFloat(value >> 16) / 255), green: Float(CGFloat(value >> 8 & 255) / 255),
                       blue: Float(CGFloat(value & 255) / 255))
    }
}

extension ThemeMode {
    var scheme: ColorScheme { self == .dark ? .dark : .light }
    init(_ scheme: ColorScheme) { self = scheme == .dark ? .dark : .light }
}

extension InterfaceFont {
    var design: Font.Design? {
        switch self { case .system: nil; case .serif: .serif; case .rounded: .rounded }
    }
    func font(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard self != .system, let descriptor = base.fontDescriptor.withDesign(self == .serif ? .serif : .rounded)
        else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}

typealias MacColorTheme = ColorTheme

extension ColorTheme {
    func accent(in mode: ThemeMode) -> NSColor {
        self[overrides: mode].accent?.nsColor ?? ParityTheme.accentColor(for: preset)
    }
}

extension EnvironmentValues {
    @Entry var yardletColorTheme = MacColorTheme()
}

enum ThemeSurface: Hashable, CaseIterable, ShapeStyle {
    case canvas, sidebar, elevated, input, review

    func native(in mode: ThemeMode) -> NSColor {
        switch (self, mode) {
        case (.canvas, .dark): NSColor(srgbRed: 0.098, green: 0.100, blue: 0.108, alpha: 1)
        case (.canvas, .light): NSColor(srgbRed: 0.988, green: 0.988, blue: 0.990, alpha: 1)
        case (.sidebar, .dark): NSColor(srgbRed: 0.125, green: 0.129, blue: 0.141, alpha: 1)
        case (.sidebar, .light): NSColor(srgbRed: 0.957, green: 0.961, blue: 0.969, alpha: 1)
        case (.elevated, .dark): NSColor(srgbRed: 0.153, green: 0.157, blue: 0.173, alpha: 1)
        case (.input, .dark): NSColor(srgbRed: 0.173, green: 0.176, blue: 0.192, alpha: 1)
        case (.elevated, .light), (.input, .light): .white
        case (.review, _): .textBackgroundColor
        }
    }

    var original: Color {
        switch self {
        case .canvas: ParityTheme.originalCanvas
        case .sidebar: ParityTheme.originalSidebar
        case .elevated: ParityTheme.originalElevated
        case .input: ParityTheme.originalInput
        case .review: Color(nsColor: .textBackgroundColor)
        }
    }

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        ThemeResolution.current(in: environment)[self]
    }

    func resolveUncached(in environment: EnvironmentValues) -> Color.Resolved {
        let mode = ThemeMode(environment.colorScheme)
        let base = self == .review ? original.resolve(in: environment) : Self.fixed[mode]![self]!
        guard let background = environment.yardletColorTheme[mode].background else { return base }
        return Self.shifted(base, onto: background, in: mode)
    }

    static func shifted(_ surface: Color.Resolved, onto background: ThemeRGB, in mode: ThemeMode) -> Color.Resolved {
        let canvas = fixed[mode]![.canvas]!
        let chosen = background.resolved
        func shifted(_ channel: Float, _ surface: Float, _ original: Float) -> Float {
            max(0, min(1, channel + surface - original))
        }
        return Color.Resolved(red: shifted(chosen.red, surface.red, canvas.red),
                              green: shifted(chosen.green, surface.green, canvas.green),
                              blue: shifted(chosen.blue, surface.blue, canvas.blue))
    }

    static func resolvedFixed(_ color: NSColor) -> Color.Resolved {
        Color(nsColor: color).resolve(in: EnvironmentValues())
    }

    private static let fixed: [ThemeMode: [ThemeSurface: Color.Resolved]] = Dictionary(
        uniqueKeysWithValues: ThemeMode.allCases.map { mode in
            var environment = EnvironmentValues()
            environment.colorScheme = mode.scheme
            return (mode, Dictionary(uniqueKeysWithValues: allCases.filter { $0 != .review }.map {
                ($0, $0.original.resolve(in: environment))
            }))
        })
}

struct MacThemeContent: ViewModifier {
    let theme: MacColorTheme
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .foregroundColor(theme[ThemeMode(scheme)].text?.color)
            .fontDesign(theme.font.design)
            .environment(\.yardletColorTheme, theme)
    }
}
