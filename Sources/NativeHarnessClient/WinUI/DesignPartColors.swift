import Foundation
import UWP
import WinUI

@MainActor
enum DesignPartColors {
    private enum Place: Hashable { case fill, words }

    private struct Key: Hashable {
        let part: WindowsDesignPart
        let state: WindowsDesignPart.State
        let place: Place
    }

    private static let standard = WindowsDesignSkins(ColorTheme(), system: .standard)
    private static var made: [Key: ThemeColor] = [:]

    static func color(_ role: @escaping ThemeColor.Role, inContrast contrast: @escaping ThemeColor.ContrastRole) -> ThemeColor {
        ThemeColor(light: UWP.Color(role(standard.light)), dark: UWP.Color(role(standard.dark)), design: role,
                   inContrast: contrast)
    }

    static func fill(_ part: WindowsDesignPart, _ state: WindowsDesignPart.State) -> ThemeColor {
        kept(Key(part: part, state: state, place: .fill)) {
            color({ part.look(state, in: $0).fill }, inContrast: { part.fill(state, in: $0) })
        }
    }

    static func words(_ part: WindowsDesignPart, _ state: WindowsDesignPart.State) -> ThemeColor {
        kept(Key(part: part, state: state, place: .words)) {
            color({ part.look(state, in: $0).words }, inContrast: { part.words(state, in: $0) })
        }
    }

    private static func kept(_ key: Key, _ make: () -> ThemeColor) -> ThemeColor {
        if let color = made[key] { return color }
        let color = make()
        made[key] = color
        return color
    }

    static let outline = color({ $0.text.faded(0) }, inContrast: { $0.text })
    static let chosen = color({ $0.fill }, inContrast: { $0.highlight.with(alpha: 0.45) })
    static let track = color({ $0.fill }, inContrast: { $0.text.with(alpha: 0.15) })
    static let card = color({ $0.card }, inContrast: { $0.window })
    static let raised = color({ $0.raised }, inContrast: { $0.window })
    static let lifted = color({ $0.lifted }, inContrast: { $0.window })
    static let edge = color({ $0.edge }, inContrast: { $0.text })
    static let plateLine = color({ skin in
        skin.skin.palette.dark ? skin.line : DesignColor(.black, DesignPlateMetrics.borderOpacity)
    }, inContrast: { $0.text })
    static let floatingLine = color({ skin in
        skin.skin.palette.dark ? skin.edge : DesignColor(.black, DesignFloatingPlateMetrics.borderOpacity)
    }, inContrast: { $0.text })
    static let accentDivider = color({ $0.onAccent.faded(0.28) }, inContrast: { $0.highlightText })

    static let field = color({ WindowsDesignFieldState.fill(isSearch: false, in: $0) }, inContrast: { $0.window })
    static let search = color({ WindowsDesignFieldState.fill(isSearch: true, in: $0) }, inContrast: { $0.window })

    private static let fieldLines = Dictionary(uniqueKeysWithValues: WindowsDesignFieldState.Line.allCases.map { line in
        (line, color({ WindowsDesignFieldState.color(line, in: $0) }, inContrast: { WindowsDesignFieldState.tone(line, in: $0) }))
    })

    static func fieldLine(_ line: WindowsDesignFieldState.Line) -> ThemeColor { fieldLines[line] ?? edge }
}
