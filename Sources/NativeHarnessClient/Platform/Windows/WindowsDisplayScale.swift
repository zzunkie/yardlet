import WinSDK

enum WindowsDisplayScale {
    static func followScreens() -> String {
        guard SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4)) else {
            return "display scale: not followed, error \(GetLastError())"
        }
        return "display scale: \(GetDpiForSystem() * 100 / 96)%, followed on every screen"
    }

    static func of(_ window: HWND?) -> Double {
        guard let window else { return 1 }
        let dpi = GetDpiForWindow(window)
        return dpi > 0 ? Double(dpi) / 96 : 1
    }
}
