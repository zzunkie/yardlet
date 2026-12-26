import Foundation
import WinSDK

@MainActor
final class WindowsTaskbarBadge {
    private var taskbar: UnsafeMutablePointer<ITaskbarList3>?
    private var icon: HICON?

    @discardableResult
    func show(_ label: String?, on window: HWND) -> Bool {
        guard let taskbar = taskbarList() else { return false }
        let calls = taskbar.pointee.lpVtbl.pointee
        guard let label, !label.isEmpty else {
            let cleared = calls.SetOverlayIcon(taskbar, window, nil, nil) >= 0
            replaceIcon(with: nil)
            return cleared
        }
        let size = Int(GetSystemMetricsForDpi(SM_CXSMICON, GetDpiForWindow(window)))
        guard let drawn = Self.icon(label, size: max(size, 16)) else { return false }
        let count = Int(label) ?? 0
        let description = L10n.format("Tasks that need your attention: %lld", count)
        let shown = description.withCString(encodedAs: UTF16.self) { words in
            calls.SetOverlayIcon(taskbar, window, drawn, words) >= 0
        }
        replaceIcon(with: drawn)
        return shown
    }

    private func replaceIcon(with drawn: HICON?) {
        if let icon { DestroyIcon(icon) }
        icon = drawn
    }

    func forgetTaskbar() {
        if let taskbar { _ = taskbar.pointee.lpVtbl.pointee.Release(taskbar) }
        taskbar = nil
    }

    private func taskbarList() -> UnsafeMutablePointer<ITaskbarList3>? {
        if let taskbar { return taskbar }
        var classID = GUID(Data1: 0x56FD_F344, Data2: 0xFD6D, Data3: 0x11D0,
                           Data4: (0x95, 0x8A, 0x00, 0x60, 0x97, 0xC9, 0xA0, 0x90))
        var interfaceID = GUID(Data1: 0xEA1A_FB91, Data2: 0x9E28, Data3: 0x4B86,
                               Data4: (0x90, 0xE9, 0x9E, 0x9F, 0x8A, 0x5E, 0xEF, 0xAF))
        var created: UnsafeMutableRawPointer?
        guard CoCreateInstance(&classID, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &interfaceID, &created) >= 0,
              let list = created?.assumingMemoryBound(to: ITaskbarList3.self) else { return nil }
        guard list.pointee.lpVtbl.pointee.HrInit(list) >= 0 else {
            _ = list.pointee.lpVtbl.pointee.Release(list)
            return nil
        }
        taskbar = list
        return list
    }

    private static let disc = (red: 0xC4, green: 0x2B, blue: 0x1C)

    private static func icon(_ label: String, size: Int) -> HICON? {
        let pixels = size * size
        guard let text = textCoverage(label, size: size) else { return nil }
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(size)
        info.bmiHeader.biHeight = -LONG(size)
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)
        var bits: UnsafeMutableRawPointer?
        guard let color = CreateDIBSection(nil, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return nil }
        defer { DeleteObject(UnsafeMutableRawPointer(color)) }
        let center = Double(size) / 2
        let radius = center
        let page = bits.bindMemory(to: UInt8.self, capacity: pixels * 4)
        for y in 0..<size {
            for x in 0..<size {
                let dx = Double(x) + 0.5 - center, dy = Double(y) + 0.5 - center
                let edge = min(max(radius - (dx * dx + dy * dy).squareRoot() + 0.5, 0), 1)
                let ink = text[y * size + x]
                let index = (y * size + x) * 4
                page[index] = blend(UInt8(disc.blue), 255, ink)
                page[index + 1] = blend(UInt8(disc.green), 255, ink)
                page[index + 2] = blend(UInt8(disc.red), 255, ink)
                page[index + 3] = UInt8((edge * 255).rounded())
            }
        }
        let maskBytes = [UInt8](repeating: 0, count: ((size + 15) / 16) * 2 * size)
        guard let mask = maskBytes.withUnsafeBytes({ CreateBitmap(Int32(size), Int32(size), 1, 1, $0.baseAddress) })
        else { return nil }
        defer { DeleteObject(UnsafeMutableRawPointer(mask)) }
        var iconInfo = ICONINFO(fIcon: true, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: color)
        return CreateIconIndirect(&iconInfo)
    }

    private static func blend(_ base: UInt8, _ top: UInt8, _ coverage: Double) -> UInt8 {
        UInt8((Double(base) * (1 - coverage) + Double(top) * coverage).rounded())
    }

    private static func textCoverage(_ label: String, size: Int) -> [Double]? {
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(size)
        info.bmiHeader.biHeight = -LONG(size)
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)
        var bits: UnsafeMutableRawPointer?
        guard let context = CreateCompatibleDC(nil) else { return nil }
        defer { DeleteDC(context) }
        guard let page = CreateDIBSection(context, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else {
            return nil
        }
        defer { DeleteObject(UnsafeMutableRawPointer(page)) }
        let previousPage = SelectObject(context, UnsafeMutableRawPointer(page))
        defer { SelectObject(context, previousPage) }
        let share = label.count <= 1 ? 0.78 : label.count == 2 ? 0.64 : 0.5
        let height = Int32((Double(size) * share).rounded())
        let font = "Segoe UI".withCString(encodedAs: UTF16.self) { face in
            CreateFontW(-height, 0, 0, 0, Int32(FW_BOLD), 0, 0, 0, DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                        DWORD(CLIP_DEFAULT_PRECIS), DWORD(ANTIALIASED_QUALITY), DWORD(DEFAULT_PITCH), face)
        }
        guard let font else { return nil }
        defer { DeleteObject(UnsafeMutableRawPointer(font)) }
        let previousFont = SelectObject(context, UnsafeMutableRawPointer(font))
        defer { SelectObject(context, previousFont) }
        SetTextColor(context, 0x00FF_FFFF)
        SetBkMode(context, Int32(TRANSPARENT))
        var area = RECT(left: 0, top: 0, right: LONG(size), bottom: LONG(size))
        _ = label.withCString(encodedAs: UTF16.self) { words in
            DrawTextW(context, words, -1, &area, UINT(DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX))
        }
        GdiFlush()
        let drawn = bits.bindMemory(to: UInt8.self, capacity: size * size * 4)
        return (0..<(size * size)).map { pixel in
            let index = pixel * 4
            return Double(max(drawn[index], drawn[index + 1], drawn[index + 2])) / 255
        }
    }
}
