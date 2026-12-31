import Foundation
import WinSDK
import WinUIApplication

@MainActor
final class WindowsHeldTitleBar {
    fileprivate static var all: [UInt: WindowsHeldTitleBar] = [:]
    private static let windowProcedureIndex: Int32 = -4
    private static let timer: UINT_PTR = 0x5948
    private static let tick: UINT = 50
    private static let longEnoughToTell: ULONGLONG = 500
    private static let buttons = [HTMINBUTTON, HTMAXBUTTON, HTCLOSE].map { WPARAM($0) }

    private let window: HWND
    fileprivate let original: LONG_PTR
    private var loops = 0
    private var isBehindDialog = false
    private var began: ULONGLONG = 0
    var isHeld: Bool { loops > 0 }
    var onMove: (@MainActor () -> Void)?
    var onTaskbarChange: (@MainActor () -> Void)? {
        didSet { if onTaskbarChange != nil { WindowsCloseToTray.hearOfTaskbar(window) } }
    }

    @discardableResult
    static func follow(_ window: UInt64) -> WindowsHeldTitleBar? {
        let handle = UInt(window)
        if let followed = all[handle] { return followed }
        guard let window = HWND(bitPattern: handle), IsWindow(window) else { return nil }
        let replacement: WNDPROC = heldTitleBarProcedure
        let previous = SetWindowLongPtrW(window, windowProcedureIndex, unsafeBitCast(replacement, to: LONG_PTR.self))
        guard previous != 0 else { return nil }
        let followed = WindowsHeldTitleBar(window, original: previous)
        all[handle] = followed
        return followed
    }

    private init(_ window: HWND, original: LONG_PTR) {
        self.window = window
        self.original = original
    }

    fileprivate func before(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> Bool {
        switch message {
        case UINT(WM_WINDOWPOSCHANGED): tellOfMove(UnsafePointer<WINDOWPOS>(bitPattern: Int(lParam))?.pointee.flags)
        case UINT(WM_TIMER) where wParam == WPARAM(Self.timer):
            XamlApplication.runMainQueue()
            return true
        case UINT(WM_ENTERSIZEMOVE), UINT(WM_ENTERMENULOOP): begin()
        case UINT(WM_NCLBUTTONDOWN) where Self.buttons.contains(wParam): begin()
        case UINT(WM_EXITSIZEMOVE), UINT(WM_EXITMENULOOP): end()
        case UINT(WM_ENABLE): follow(isBehindDialog: wParam == 0)
        case UINT(WM_NCDESTROY):
            loops = 0
            KillTimer(window, Self.timer)
            _ = SetWindowLongPtrW(window, Self.windowProcedureIndex, original)
            Self.all[UInt(bitPattern: window)] = nil
        default: tellOfTaskbar(message)
        }
        return false
    }

    private func tellOfMove(_ flags: UINT?) {
        let stays = UINT(SWP_NOMOVE) | UINT(SWP_NOSIZE)
        if let flags, flags & stays != stays { onMove?() }
    }

    private func tellOfTaskbar(_ message: UINT) {
        guard let onTaskbarChange, message == UINT(WM_DPICHANGED) || WindowsCloseToTray.isTaskbarButton(message) else { return }
        Task { @MainActor in onTaskbarChange() }
    }

    fileprivate func after(_ message: UINT, _ wParam: WPARAM) {
        if message == UINT(WM_NCLBUTTONDOWN), Self.buttons.contains(wParam) { end() }
    }

    private func follow(isBehindDialog: Bool) {
        guard isBehindDialog != self.isBehindDialog else { return }
        self.isBehindDialog = isBehindDialog
        if isBehindDialog { begin() } else { end() }
    }

    private func begin() {
        loops += 1
        guard loops == 1 else { return }
        began = GetTickCount64()
        _ = SetTimer(window, Self.timer, Self.tick, nil)
    }

    private func end() {
        guard loops > 0 else { return }
        loops -= 1
        guard loops == 0 else { return }
        KillTimer(window, Self.timer)
        let length = GetTickCount64() - began
        if length >= Self.longEnoughToTell { QAEventLog.shared.write("window: went on while held for \(length) ms") }
    }
}

private func heldTitleBarProcedure(_ window: HWND?, _ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    let handle = UInt(bitPattern: window)
    let (isDone, original): (Bool, LONG_PTR) = MainActor.assumeIsolated {
        guard let held = WindowsHeldTitleBar.all[handle] else { return (false, 0) }
        return (held.before(message, wParam, lParam), held.original)
    }
    if isDone { return 0 }
    guard original != 0 else { return DefWindowProcW(window, message, wParam, lParam) }
    let result = CallWindowProcW(unsafeBitCast(original, to: WNDPROC.self), window, message, wParam, lParam)
    if message == UINT(WM_NCLBUTTONDOWN) {
        MainActor.assumeIsolated { WindowsHeldTitleBar.all[handle]?.after(message, wParam) }
    }
    return result
}
