import WinSDK
import WinUI

@MainActor
enum WindowKeyboard {
    private static var waiting: Set<UInt64> = []

    static func mayMove(in part: UIElement?) -> Bool {
        guard let window = TaskKeys.window(of: part), isInAnotherWindow(than: window) else { return true }
        waiting.insert(window)
        return false
    }

    static func comesTo(_ window: UInt64, by activation: WindowActivationState?) -> Bool {
        guard let activation, activation != .deactivated else { return false }
        return waiting.remove(window) != nil && activation == .codeActivated
    }

    private static func isInAnotherWindow(than window: UInt64) -> Bool {
        guard let active = GetActiveWindow(), let front = GetAncestor(active, UINT(GA_ROOTOWNER)) else { return false }
        return UInt64(UInt(bitPattern: front)) != window
    }
}
