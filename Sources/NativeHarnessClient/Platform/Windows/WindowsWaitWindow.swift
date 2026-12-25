import WinSDK

final class WindowsWaitWindow {
    private static let width: Int32 = 440
    private static let height: Int32 = 84
    private static let edge: Int32 = 24
    private let window: HWND
    private let font: HFONT?

    init?(_ words: String) {
        let dpi = GetDpiForSystem()
        func pixels(_ length: Int32) -> Int32 { MulDiv(length, Int32(dpi), 96) }
        let style = DWORD(WS_CAPTION), more = DWORD(WS_EX_APPWINDOW)
        var frame = RECT(left: 0, top: 0, right: pixels(Self.width), bottom: pixels(Self.height))
        _ = AdjustWindowRectExForDpi(&frame, style, false, more, dpi)
        let width = frame.right - frame.left, height = frame.bottom - frame.top
        let left = (GetSystemMetrics(SM_CXSCREEN) - width) / 2, top = (GetSystemMetrics(SM_CYSCREEN) - height) / 2
        guard let window = Self.make("#32770", YardletProduct.name, more, style, (left, top, width, height), in: nil) else { return nil }
        self.window = window
        var metrics = NONCLIENTMETRICSW()
        metrics.cbSize = UINT(MemoryLayout<NONCLIENTMETRICSW>.size)
        font = SystemParametersInfoForDpi(UINT(SPI_GETNONCLIENTMETRICS), metrics.cbSize, &metrics, 0, dpi)
            ? CreateFontIndirectW(&metrics.lfMessageFont) : nil
        let place = (pixels(Self.edge), pixels(Self.edge), pixels(Self.width - 2 * Self.edge), pixels(Self.height - Self.edge))
        if let label = Self.make("STATIC", words, 0, DWORD(WS_CHILD | WS_VISIBLE), place, in: window), let font {
            _ = SendMessageW(label, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font)), 1)
        }
        _ = ShowWindow(window, SW_SHOWNORMAL)
        _ = UpdateWindow(window)
    }

    func answerMessages() {
        var message = MSG()
        while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
            _ = TranslateMessage(&message)
            _ = DispatchMessageW(&message)
        }
    }

    func close() {
        _ = DestroyWindow(window)
        if let font { _ = DeleteObject(font) }
    }

    private static func make(_ kind: String, _ words: String, _ more: DWORD, _ style: DWORD,
                             _ place: (x: Int32, y: Int32, width: Int32, height: Int32), in parent: HWND?) -> HWND? {
        kind.withCString(encodedAs: UTF16.self) { kind in
            words.withCString(encodedAs: UTF16.self) { words in
                CreateWindowExW(more, kind, words, style, place.x, place.y, place.width, place.height, parent, nil,
                                GetModuleHandleW(nil), nil)
            }
        }
    }
}
