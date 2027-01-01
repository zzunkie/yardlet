import Foundation
import WinUI

@MainActor
enum WindowsControlColors {
    static func install() {
        guard let resources = Application.current?.resources else { return }
        for (key, color) in colors + (NewDesign.shows(.colors) ? designColors : []) { _ = resources.insert(key, color.brush) }
        guard NewDesign.shows(.modelPicker) else { return }
        _ = resources.insert("FlyoutThemeMaxWidth", WindowsDesignPickerRoom.widestPresenter)
    }

    private static var designColors: [(String, ThemeColor)] {
        func each(_ key: String, _ states: [String], _ color: ThemeColor) -> [(String, ThemeColor)] {
            states.map { (key + $0, color) }
        }
        let pointed = ["", "PointerOver", "Pressed"], typed = ["", "PointerOver", "Focused"]
        let text = WindowsTheme.text, text2 = WindowsTheme.secondaryText, raised = WindowsTheme.raised, edge = WindowsTheme.edge
        var colors: [(String, ThemeColor)] = [
            ("ContentDialogBackground", raised), ("ContentDialogTopOverlay", raised), ("ContentDialogForeground", text),
            ("ContentDialogBorderBrush", edge), ("ContentDialogSeparatorBorderBrush", WindowsTheme.separator),
            ("FlyoutPresenterBackground", raised), ("FlyoutBorderThemeBrush", edge),
            ("MenuFlyoutPresenterBackground", raised), ("MenuFlyoutPresenterBorderBrush", edge),
            ("MenuFlyoutSeparatorBackground", WindowsTheme.separator),
            ("MenuFlyoutSubItemBackgroundSubMenuOpened", WindowsTheme.hoverFill),
            ("MenuFlyoutSubItemForegroundSubMenuOpened", text),
            ("ToolTipBackground", raised), ("ToolTipBackgroundBrush", raised), ("ToolTipBorderBrush", edge),
            ("ToolTipForeground", text), ("ToolTipForegroundBrush", text),
            ("ComboBoxDropDownBackground", raised), ("ComboBoxDropDownBorderBrush", edge),
            ("ComboBoxDropDownGlyphForeground", text2), ("ComboBoxItemPillFillBrush", WindowsTheme.accent),
            ("TextControlSelectionHighlightColor", WindowsTheme.selection),
            ("ButtonBackground", ConversationStyle.buttonFill), ("ButtonBackgroundPointerOver", ConversationStyle.buttonFillOver),
            ("ButtonBackgroundPressed", ConversationStyle.buttonFillPressed)
        ]
        for control in ["SystemControl", "ListViewItem", "GridViewItem", "CalendarView"] {
            colors += [(control + "FocusVisualPrimaryBrush", WindowsTheme.focus),
                       (control + "FocusVisualSecondaryBrush", WindowsTheme.raisedCardFill)]
        }
        for item in ["MenuFlyoutItem", "MenuFlyoutSubItem", "ComboBoxItem"] {
            colors += each(item + "Foreground", pointed, text)
            colors += [(item + "BackgroundPointerOver", WindowsTheme.hoverFill),
                       (item + "BackgroundPressed", WindowsTheme.selectedFill)]
        }
        colors += each("ButtonForeground", pointed, text) + each("ButtonBorderBrush", pointed, WindowsTheme.separator)
        colors += each("ComboBoxForeground", pointed, text) + each("ComboBoxBackground", pointed, WindowsTheme.input)
        colors += each("ComboBoxBorderBrush", pointed, edge)
        colors += each("TextControlForeground", typed, text) + each("TextControlPlaceholderForeground", typed, text2)
        colors += each("TextControlBackground", typed, WindowsTheme.input)
        colors += each("TextControlBorderBrush", ["", "PointerOver"], edge)
        colors += each("ScrollBarThumbFill", pointed, text2) + each("ScrollBarButtonArrowForeground", pointed, text2)
        colors += [("ScrollBarPanningThumbBackground", text2), ("ScrollBarThumbBackground", text2)]
        return colors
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
