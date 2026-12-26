import WinSDK

enum BrowserPanelCommand: Equatable {
    case find, findNext, findPrevious, focusAddress, reload, reloadIgnoringCache, print, back, forward, devTools
    case newTab, closeTab, reopenClosedTab, nextTab, previousTab
    case selectTab(Int)
    case zoom(BrowserZoomAction)

    static func of(_ press: TerminalKeys.Press, inPage: Bool, table: WindowsShortcutTable = .standard) -> Self? {
        guard let command = table.commands(for: WindowsKeyChord(press), in: .browser).first.flatMap(Self.init) ?? mouseKey(press) else {
            return nil
        }
        return inPage || command.worksOutsidePage ? command : nil
    }

    init?(_ shortcut: WindowsShortcut) {
        switch shortcut {
        case .browserNew: self = .newTab
        case .browserClose: self = .closeTab
        case .browserReopen: self = .reopenClosedTab
        case .browserNext: self = .nextTab
        case .browserPrevious: self = .previousTab
        case .browserFind: self = .find
        case .browserFindNext: self = .findNext
        case .browserFindPrevious: self = .findPrevious
        case .browserAddress: self = .focusAddress
        case .browserReload: self = .reload
        case .browserHardReload: self = .reloadIgnoringCache
        case .browserBack: self = .back
        case .browserForward: self = .forward
        case .browserZoomIn: self = .zoom(.zoomIn)
        case .browserZoomOut: self = .zoom(.zoomOut)
        case .browserReset: self = .zoom(.reset)
        case .browserPrint: self = .print
        case .browserDevTools: self = .devTools
        case let .browserTab(number): self = .selectTab(number)
        default: return nil
        }
    }

    private static func mouseKey(_ press: TerminalKeys.Press) -> Self? {
        guard !press.control, !press.shift, !press.alt else { return nil }
        return press.key == VK_BROWSER_BACK ? .back : press.key == VK_BROWSER_FORWARD ? .forward : nil
    }

    static func staysInPage(_ press: TerminalKeys.Press, table: WindowsShortcutTable = .standard) -> Bool {
        press.control && !press.shift && !press.alt && press.key == letter("B")
            && !table.commands(for: WindowsKeyChord(press), in: .window).contains(where: table.isCustomized)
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

    private var worksOutsidePage: Bool {
        switch self {
        case .find, .findNext, .findPrevious, .focusAddress, .reload, .reloadIgnoringCache, .print, .devTools, .newTab,
             .closeTab, .reopenClosedTab: true
        case .back, .forward, .nextTab, .previousTab, .selectTab, .zoom: false
        }
    }
}
