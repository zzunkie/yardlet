import Foundation

enum WindowsDesignPart: CaseIterable, Hashable, Sendable {
    case primary, plain, quiet, destructive, quietDestructive, tool

    enum State: CaseIterable, Hashable, Sendable {
        case rest, hovered, pressed, disabled
    }

    struct Look: Equatable {
        let fill: DesignColor
        let words: DesignColor
    }

    private var disabledShare: Double {
        self == .tool ? DesignToolGroupMetrics.disabledOpacity : DesignButtonMetrics.disabledOpacity
    }

    func look(_ state: State, in skin: WindowsDesignSkin) -> Look {
        let fill = fill(isOver: state == .hovered || state == .pressed, in: skin)
        let words = words(isOver: state == .hovered || state == .pressed, in: skin)
        switch state {
        case .rest, .hovered: return Look(fill: fill, words: words)
        case .pressed: return faded(fill, words, DesignButtonMetrics.pressedOpacity)
        case .disabled: return faded(fill, words, disabledShare)
        }
    }

    private func faded(_ fill: DesignColor, _ words: DesignColor, _ share: Double) -> Look {
        Look(fill: fill.faded(share), words: self == .primary ? words : words.faded(share))
    }

    private func fill(isOver: Bool, in skin: WindowsDesignSkin) -> DesignColor {
        switch self {
        case .primary: isOver ? Self.accentOver(in: skin) : skin.accent
        case .plain, .destructive: isOver ? skin.fillHover : skin.fill
        case .quiet, .quietDestructive, .tool: isOver ? skin.hover : skin.hover.faded(0)
        }
    }

    private func words(isOver: Bool, in skin: WindowsDesignSkin) -> DesignColor {
        switch self {
        case .primary: skin.onAccent
        case .plain, .tool: skin.text
        case .quiet: isOver ? skin.text : skin.text2
        case .destructive, .quietDestructive: Self.badWords(in: skin)
        }
    }

    static func accentOver(in skin: WindowsDesignSkin) -> DesignColor {
        let accent = skin.accent.rgb, words = skin.onAccent.rgb
        let lighter = accent.mixed(with: .white, skin.skin.palette.dark ? 0.14 : 0.12)
        guard lighter.contrast(with: words) < 4.5 else { return DesignColor(lighter) }
        let away: ThemeRGB = words.luminance > accent.luminance ? .black : .white
        return DesignColor(accent.mixed(with: away, 0.12))
    }

    private static func badWords(in skin: WindowsDesignSkin) -> DesignColor {
        let grounds = WindowsDesignSkin.grounds(of: skin.skin)
            + WindowsDesignSkin.surfaces(of: skin.skin).map { skin.fillHover.over($0) }
        return DesignColor(skin.bad.rgb.readable(on: grounds, toward: skin.text.rgb))
    }

    func fill(_ state: State, in colors: WindowsContrastColors) -> ThemeTone {
        switch state {
        case .rest:
            switch self {
            case .primary: colors.highlight
            case .plain, .destructive: colors.text.with(alpha: 0.15)
            case .quiet, .quietDestructive, .tool: colors.window.with(alpha: 0)
            }
        case .hovered: self == .primary ? colors.highlight.with(alpha: 0.9) : colors.highlight.with(alpha: 0.25)
        case .pressed: self == .primary ? colors.highlight.with(alpha: 0.8) : colors.highlight.with(alpha: 0.45)
        case .disabled: colors.window.with(alpha: 0)
        }
    }

    func words(_ state: State, in colors: WindowsContrastColors) -> ThemeTone {
        if state == .disabled { return colors.disabledText.contrast(with: colors.window) < 3 ? colors.text : colors.disabledText }
        return self == .primary ? colors.highlightText : colors.text
    }
}

enum WindowsDesignButtonSize: CaseIterable, Sendable {
    case regular, small, mini

    var height: Double {
        switch self {
        case .regular: Double(DesignMetrics.button)
        case .small: Double(DesignMetrics.small)
        case .mini: Double(DesignButtonMetrics.mini)
        }
    }

    var side: Double {
        switch self {
        case .regular: Double(DesignButtonMetrics.side)
        case .small: Double(DesignButtonMetrics.smallSide)
        case .mini: Double(DesignButtonMetrics.miniSide)
        }
    }
}

enum WindowsDesignTool: CaseIterable, Sendable {
    case round, grouped, alone, sidebar

    var width: Double {
        switch self {
        case .round: Double(DesignIconButtonMetrics.size)
        case .grouped: Double(DesignToolGroupMetrics.toolWidth)
        case .alone: Double(DesignToolGroupMetrics.aloneSize)
        case .sidebar: Double(DesignSidebarToolMetrics.width)
        }
    }

    var height: Double {
        switch self {
        case .round: Double(DesignIconButtonMetrics.size)
        case .grouped: Double(DesignToolGroupMetrics.toolHeight)
        case .alone: Double(DesignToolGroupMetrics.aloneSize)
        case .sidebar: Double(DesignSidebarToolMetrics.height)
        }
    }

    var glyph: Double {
        switch self {
        case .round: height * Double(DesignIconButtonMetrics.glyphShare)
        case .grouped, .alone: Double(DesignToolGroupMetrics.glyph)
        case .sidebar: Double(DesignSidebarToolMetrics.glyph)
        }
    }

    var part: WindowsDesignPart { self == .round ? .quiet : .tool }

    func radius(height: Double) -> Double {
        self == .sidebar ? Double(DesignSidebarToolMetrics.radius) : height / 2
    }
}

struct WindowsDesignFieldState: Equatable, Sendable {
    var isFocused = false
    var isHovered = false
    var isRefused = false
    var isEnabled = true

    enum Line: CaseIterable, Sendable { case rest, hovered, focused, refused }

    static let disabledShare = 0.5

    var line: Line {
        if isRefused { return .refused }
        guard isEnabled else { return .rest }
        return isFocused ? .focused : isHovered ? .hovered : .rest
    }

    static func color(_ line: Line, in skin: WindowsDesignSkin) -> DesignColor {
        switch line {
        case .rest: skin.line
        case .hovered: skin.edge
        case .focused: DesignColor(skin.text.rgb, skin.skin.strong ? 0.9 : 0.42)
        case .refused: skin.bad
        }
    }

    static func tone(_ line: Line, in colors: WindowsContrastColors) -> ThemeTone {
        line == .focused || line == .refused ? colors.highlight : colors.text
    }

    static func fill(isSearch: Bool, in skin: WindowsDesignSkin) -> DesignColor {
        if skin.skin.palette.dark { return skin.hover }
        return isSearch ? skin.raised.faded(0.62) : skin.raised
    }
}

enum WindowsDesignRoom {
    static func whole(parts: [Double], padding: Double = Double(DesignSegmentMetrics.padding)) -> Double {
        parts.reduce(2 * padding, +)
    }

    static func fits(_ whole: Double, in room: Double) -> Bool { whole <= room + 0.5 }

    static func next(from index: Int, by step: Int, of count: Int) -> Int? {
        let next = index + step
        return (0..<count).contains(next) ? next : nil
    }
}

enum WindowsDesignShare {
    static func share(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }
    static func warns(used value: Double) -> Bool { share(value) >= DesignProgressMetrics.warningShare }
    static func percent(_ value: Double) -> String { "\(Int((share(value) * 100).rounded()))%" }
}

extension DesignColor {
    func faded(_ share: Double) -> DesignColor { DesignColor(rgb, alpha * share) }
}
