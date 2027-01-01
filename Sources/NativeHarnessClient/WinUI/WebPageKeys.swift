import UWP
import WinSDK

@MainActor
protocol PageInDialog: AnyObject {
    var closeDialog: (@MainActor () -> Void)? { get }
}

@MainActor
protocol PageWithOwnKeys: AnyObject {
    func takes(_ chord: WindowsKeyChord, isHeld: Bool) -> Bool
}

@MainActor
enum WebPageKeys {
    static weak var panel: BrowserPanel?
    static weak var hostPane: RemoteBrowserPane?
    static var window: (@MainActor (_ press: TerminalKeys.Press, _ window: UInt64) -> Bool)?
    private static weak var view: AnyObject?

    static func focusView(_ page: AnyObject?, was old: AnyObject?) {
        if let page { view = page } else if view === old { view = nil }
    }

    static var hasKeyboard: Bool { view != nil || panel?.hasPageKeyboard == true }

    static var returnToPage: (@MainActor () -> Void)? {
        guard let panel, panel.hasPageKeyboard else { return nil }
        return { [weak panel] in panel?.focusPage() }
    }

    static var opensBehind: Bool { TaskKeys.isControlDown && !TaskKeys.isShiftDown }

    static func take(_ message: MSG) -> Bool {
        guard isPage(message.hwnd) else { return false }
        if view != nil { return takeInView(message) }
        guard let panel, panel.hasPageKeyboard,
              let press = TaskKeys.terminalPress(Int32(truncatingIfNeeded: message.wParam)) else { return false }
        if isRepeated(press, in: message) || panel.take(press, inPage: true) { return true }
        if panel.place == .panel, !staysInPage(press), windowTakes(press, from: message) { return true }
        if panel.holdsKey(press) { return true }
        if !BrowserPanelCommand.isModifier(press) { panel.typed() }
        return false
    }

    private static func takeInView(_ message: MSG) -> Bool {
        guard let press = TaskKeys.terminalPress(Int32(truncatingIfNeeded: message.wParam)), !staysInPage(press)
        else { return false }
        if let close = (view as? any PageInDialog)?.closeDialog {
            guard BrowserPanelCommand.isEscape(press) else { return false }
            close()
            return true
        }
        if let page = view as? any PageWithOwnKeys, page.takes(WindowsKeyChord(press), isHeld: isHeld(message)) { return true }
        return isRepeated(press, in: message) || windowTakes(press, from: message)
    }

    private static func staysInPage(_ press: TerminalKeys.Press) -> Bool {
        BrowserPanelCommand.staysInPage(press, table: WindowsShortcutPreferences.shared.table)
    }

    private static func windowTakes(_ press: TerminalKeys.Press, from message: MSG) -> Bool {
        window?(press, UInt64(UInt(bitPattern: GetAncestor(message.hwnd, UINT(GA_ROOT))))) == true
    }

    private static func isRepeated(_ press: TerminalKeys.Press, in message: MSG) -> Bool {
        isHeld(message) && TaskKeys.actsOnce(press)
    }

    private static func isHeld(_ message: MSG) -> Bool { message.lParam & 0x4000_0000 != 0 }

    static func takeInPanel(_ press: TerminalKeys.Press, isHeld: Bool) -> Bool {
        let isRepeated = isHeld && TaskKeys.actsOnce(press)
        if let hostPane, hostPane.hasKeyboard { return isRepeated || hostPane.take(press, isHeld: isHeld) }
        guard let panel, panel.hasControlKeyboard else { return false }
        return isRepeated || panel.take(press, inPage: panel.place == .window)
    }

    static func isPage(_ window: HWND?) -> Bool {
        var name = [WCHAR](repeating: 0, count: 64)
        let count = GetClassNameW(window, &name, Int32(name.count))
        return String(decoding: name.prefix(Int(max(0, count))), as: UTF16.self) == "Chrome_WidgetWin_0"
    }
}
