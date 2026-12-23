import UWP
import WinSDK

@MainActor
enum WebPageKeys {
    static weak var panel: BrowserPanel?
    static var window: (@MainActor (TerminalKeys.Press) -> Bool)?

    static var opensBehind: Bool { TaskKeys.isControlDown && !TaskKeys.isShiftDown }

    static func take(_ message: MSG) -> Bool {
        guard let panel, panel.hasPageKeyboard, isPage(message.hwnd),
              let press = TaskKeys.terminalPress(Int32(truncatingIfNeeded: message.wParam)) else { return false }
        if panel.take(press, inPage: true) { return true }
        if panel.place == .panel, !BrowserPanelCommand.staysInPage(press), window?(press) == true { return true }
        if panel.holdsKey(press) { return true }
        if !BrowserPanelCommand.isModifier(press) { panel.typed() }
        return false
    }

    static func takeInPanel(_ press: TerminalKeys.Press) -> Bool {
        guard let panel, panel.hasControlKeyboard else { return false }
        return panel.take(press, inPage: false)
    }

    private static func isPage(_ window: HWND?) -> Bool {
        var name = [WCHAR](repeating: 0, count: 64)
        let count = GetClassNameW(window, &name, Int32(name.count))
        return String(decoding: name.prefix(Int(max(0, count))), as: UTF16.self) == "Chrome_WidgetWin_0"
    }
}
