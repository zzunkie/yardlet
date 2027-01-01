import Foundation
import UWP
import WinUI

@MainActor
enum TerminalColors {
    private struct Look: Hashable {
        let ink: TerminalInk
        let isDim: Bool
    }

    static let text = ThemeColor(light: .gray(0.16), dark: color(0xDADDE2), design: \.text)
    static let background = ThemeColor(light: .gray(0.985), dark: color(0x14161A), design: \.main)
    static let selection = ThemeColor(light: .rgba(0.16, 0.36, 0.62, 0.22), dark: .rgba(0.47, 0.65, 0.89, 0.30),
                                      design: { $0.accentShade(light: 0.22, dark: 0.30) })
    private static let palette = zip(TerminalPalette.light, TerminalPalette.dark).map { ThemeColor(light: color($0), dark: color($1)) }
    static let dimText = ThemeColor(light: color(0x292929, alpha: dimAlpha), dark: color(0xDADDE2, alpha: dimAlpha),
                                    design: { DesignColor($0.text.rgb, dimShare) })
    private static let dimPalette = zip(TerminalPalette.light, TerminalPalette.dark).map {
        ThemeColor(light: color($0, alpha: dimAlpha), dark: color($1, alpha: dimAlpha))
    }
    static let dimShare = Double(dimAlpha) / 255
    private static let dimAlpha: UInt8 = 150
    private static var fixed: [Look: SolidColorBrush] = [:]

    static func brush(_ ink: TerminalInk, isDim: Bool = false) -> SolidColorBrush {
        switch ink {
        case .text: return (isDim ? dimText : text).brush
        case .background: return background.brush
        case let .palette(index): return (isDim ? dimPalette : palette)[index].brush
        case let .rgb(value):
            let look = Look(ink: ink, isDim: isDim)
            if let brush = fixed[look] { return brush }
            if fixed.count > 1_024 { fixed = [:] }
            let brush = SolidColorBrush(color(value, alpha: isDim ? dimAlpha : 255))
            fixed[look] = brush
            return brush
        }
    }

    private static func color(_ value: UInt32, alpha: UInt8 = 255) -> UWP.Color {
        UWP.Color(a: alpha, r: UInt8(value >> 16 & 255), g: UInt8(value >> 8 & 255), b: UInt8(value & 255))
    }
}
