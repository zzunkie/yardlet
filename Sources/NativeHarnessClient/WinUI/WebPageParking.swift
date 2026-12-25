import Foundation
import UWP
import WinAppSDK
import WinSDK
import WinUI

@MainActor
final class WebPageParking {
    private var window: Window?
    private var grid: Grid?

    func opened() -> Grid {
        if let grid { return grid }
        let window = Window(), grid = Grid()
        window.title = YardletProduct.name
        window.content = grid
        let handle = HWND(bitPattern: UInt(window.appWindow.id.value))
        if let handle {
            let style = GetWindowLongPtrW(handle, GWL_EXSTYLE)
            _ = SetWindowLongPtrW(handle, GWL_EXSTYLE, style | LONG_PTR(WS_EX_NOACTIVATE) | LONG_PTR(WS_EX_TOOLWINDOW))
        }
        try? window.appWindow.move(PointInt32(x: -30_000, y: -30_000))
        let scale = WindowsDisplayScale.of(handle)
        try? window.appWindow.resize(SizeInt32(width: Int32((1280 * scale).rounded()), height: Int32((800 * scale).rounded())))
        try? window.appWindow.show(false)
        self.window = window
        self.grid = grid
        return grid
    }

    func close() {
        grid?.children.clear()
        try? window?.close()
        window = nil
        grid = nil
    }
}
