import WinSDK

enum BrowserPanelCommand: Equatable {
    case find, findNext, findPrevious, focusAddress, reload, reloadIgnoringCache, print, back, forward, devTools
    case newTab, closeTab, reopenClosedTab, nextTab, previousTab
    case selectTab(Int)
    case zoom(BrowserZoomAction)

    static func of(_ press: TerminalKeys.Press, inPage: Bool) -> Self? {
        guard let command = control(press) ?? key(press) else { return nil }
        return inPage || command.worksOutsidePage ? command : nil
    }

    static func staysInPage(_ press: TerminalKeys.Press) -> Bool {
        press.control && !press.shift && !press.alt && press.key == letter("B")
    }

    static func isModifier(_ press: TerminalKeys.Press) -> Bool {
        [VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN, VK_CAPITAL].contains(press.key)
    }

    static func isEscape(_ press: TerminalKeys.Press) -> Bool {
        press.key == VK_ESCAPE && !press.control && !press.shift && !press.alt
    }

    static func isCopy(_ press: TerminalKeys.Press) -> Bool {
        press.control && !press.shift && !press.alt && (press.key == letter("C") || press.key == VK_INSERT)
    }

    private static func letter(_ letter: Unicode.Scalar) -> Int32 { Int32(letter.value) }

    private static func control(_ press: TerminalKeys.Press) -> Self? {
        guard press.control, !press.alt else { return nil }
        switch (press.key, press.shift) {
        case (letter("F"), false): return .find
        case (letter("G"), let shift): return shift ? .findPrevious : .findNext
        case (letter("L"), false): return .focusAddress
        case (letter("R"), let shift): return shift ? .reloadIgnoringCache : .reload
        case (VK_F5, false): return .reloadIgnoringCache
        case (letter("P"), false): return .print
        case (letter("I"), true): return .devTools
        case (letter("T"), let shift): return shift ? .reopenClosedTab : .newTab
        case (letter("W"), false), (VK_F4, false): return .closeTab
        case (VK_TAB, let shift): return shift ? .previousTab : .nextTab
        case (VK_NEXT, false): return .nextTab
        case (VK_PRIOR, false): return .previousTab
        case (letter("1")...letter("9"), false): return .selectTab(Int(press.key - letter("0")))
        case (VK_OEM_PLUS, _), (VK_ADD, false): return .zoom(.zoomIn)
        case (VK_OEM_MINUS, false), (VK_SUBTRACT, false): return .zoom(.zoomOut)
        case (letter("0"), false), (VK_NUMPAD0, false): return .zoom(.reset)
        default: return nil
        }
    }

    private static func key(_ press: TerminalKeys.Press) -> Self? {
        guard !press.control else { return nil }
        switch (press.key, press.shift, press.alt) {
        case (VK_F3, let shift, false): return shift ? .findPrevious : .findNext
        case (VK_F5, let shift, false): return shift ? .reloadIgnoringCache : .reload
        case (VK_F12, false, false): return .devTools
        case (letter("D"), false, true): return .focusAddress
        case (VK_LEFT, false, true), (VK_BROWSER_BACK, false, false): return .back
        case (VK_RIGHT, false, true), (VK_BROWSER_FORWARD, false, false): return .forward
        default: return nil
        }
    }

    private var worksOutsidePage: Bool {
        switch self {
        case .find, .findNext, .findPrevious, .focusAddress, .reload, .reloadIgnoringCache, .print, .devTools, .newTab,
             .closeTab, .reopenClosedTab: true
        case .back, .forward, .nextTab, .previousTab, .selectTab, .zoom: false
        }
    }
}
