import Foundation
import WinUI

@MainActor
enum WindowsControlColors {
    static func install() {
        guard let resources = Application.current?.resources else { return }
        for (key, color) in colors { _ = resources.insert(key, color.brush) }
    }

    private static var colors: [(String, ThemeColor)] {
        let fill: [(String, ThemeColor)] = [("", WindowsTheme.accent), ("PointerOver", WindowsTheme.accentPointerOver),
                                            ("Pressed", WindowsTheme.accentPressed)]
        var colors: [(String, ThemeColor)] = [
            ("TextControlBorderBrushFocused", WindowsTheme.accent),
            ("ProgressRingForegroundThemeBrush", WindowsTheme.accent),
            ("ProgressBarForeground", WindowsTheme.accent),
            ("ListViewItemSelectionIndicatorBrush", WindowsTheme.accent),
            ("HyperlinkButtonForeground", WindowsTheme.accentText),
            ("HyperlinkButtonForegroundPointerOver", WindowsTheme.accentText),
            ("HyperlinkButtonForegroundPressed", WindowsTheme.accentText)
        ]
        for (state, color) in fill {
            colors += [("ToggleSwitchFillOn" + state, color), ("ToggleSwitchStrokeOn" + state, color),
                       ("ToggleSwitchKnobFillOn" + state, WindowsTheme.onAccent),
                       ("AccentButtonBackground" + state, color), ("AccentButtonForeground" + state, WindowsTheme.onAccent),
                       ("CheckBoxCheckBackgroundFillChecked" + state, color),
                       ("CheckBoxCheckBackgroundStrokeChecked" + state, color),
                       ("CheckBoxCheckGlyphForegroundChecked" + state, WindowsTheme.onAccent),
                       ("RadioButtonOuterEllipseCheckedFill" + state, color),
                       ("RadioButtonOuterEllipseCheckedStroke" + state, color),
                       ("RadioButtonCheckGlyphFill" + state, WindowsTheme.onAccent),
                       ("SliderTrackValueFill" + state, color), ("SliderThumbBackground" + state, color)]
        }
        return colors
    }
}
