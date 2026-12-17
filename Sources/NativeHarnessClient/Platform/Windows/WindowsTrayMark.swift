import Foundation
import WinSDK

/// The notification area's icon as the Mac's menu bar draws its own (`MenuBarIcon.template(from:)`): the light parts
/// of Yardlet's icon, the wheel and its dot, cut from the dark tile and scaled to fill the slot less a margin of an
/// eighteenth, in one color. Windows has no template images, so the color follows the taskbar: white on a dark
/// taskbar, black on a light one, redrawn when the person switches.
enum WindowsTrayMark {
    /// The mark's coverage, `target`×`target` values from 0 to 255, from an icon's pixels: `side`×`side`, top-down,
    /// four bytes each in Windows' order (blue, green, red, alpha), alpha not premultiplied. Nil when the icon has no
    /// light part to cut out.
    static func coverage(bgra: [UInt8], side: Int, target: Int) -> [UInt8]? {
        guard side > 0, target > 0, bgra.count >= side * side * 4 else { return nil }
        func lightness(_ pixel: Int) -> Double {
            let index = pixel * 4
            return (0.0722 * Double(bgra[index]) + 0.7152 * Double(bgra[index + 1]) + 0.2126 * Double(bgra[index + 2]))
                / 255
        }
        var minX = side, minY = side, maxX = -1, maxY = -1
        var ink = [Double](repeating: 0, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                let pixel = y * side + x
                let alpha = bgra[pixel * 4 + 3]
                guard alpha > 0 else { continue }
                let light = lightness(pixel)
                ink[pixel] = min(max((light - 0.3) / 0.35, 0), 1) * Double(alpha) / 255
                guard alpha >= 128, light > 0.6 else { continue }
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let markSide = Double(max(maxX - minX, maxY - minY) + 1)
        let centerX = Double(minX + maxX + 1) / 2, centerY = Double(minY + maxY + 1) / 2
        let margin = Double(target) / 18
        let perPixel = markSide / (Double(target) - 2 * margin)
        let half = Double(target) / 2
        var result = [UInt8](repeating: 0, count: target * target)
        for row in 0..<target {
            let top = centerY + (Double(row) - half) * perPixel, bottom = top + perPixel
            for column in 0..<target {
                let left = centerX + (Double(column) - half) * perPixel, right = left + perPixel
                var sum = 0.0
                var y = Int(top.rounded(.down))
                while Double(y) < bottom {
                    let height = min(bottom, Double(y + 1)) - max(top, Double(y))
                    if y >= 0, y < side, height > 0 {
                        var x = Int(left.rounded(.down))
                        while Double(x) < right {
                            let width = min(right, Double(x + 1)) - max(left, Double(x))
                            if x >= 0, x < side, width > 0 { sum += ink[y * side + x] * width * height }
                            x += 1
                        }
                    }
                    y += 1
                }
                result[row * target + column] = UInt8(min(max(sum / (perPixel * perPixel), 0), 1) * 255 + 0.5)
            }
        }
        return result
    }

    /// Whether the taskbar is light: Settings › Personalization › Colors › "Choose your default Windows mode".
    static var taskbarIsLight: Bool {
        var value: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        let read = "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize".withCString(encodedAs: UTF16.self) { key in
            "SystemUsesLightTheme".withCString(encodedAs: UTF16.self) { name in
                RegGetValueW(HKEY_CURRENT_USER, key, name, DWORD(RRF_RT_REG_DWORD), nil, &value, &size)
            }
        }
        return read == ERROR_SUCCESS && value != 0
    }

    /// The mark of the icon in `file` (an executable or an .ico), `size` pixels square, for a light or dark taskbar.
    static func icon(from file: URL, size: Int, light: Bool) -> HICON? {
        let sampleSide = 256
        var source: HICON?
        let found = file.nativePath.withCString(encodedAs: UTF16.self) { path in
            PrivateExtractIconsW(path, 0, Int32(sampleSide), Int32(sampleSide), &source, nil, 1, 0)
        }
        guard found != 0, found != UINT.max, let source else { return nil }
        defer { DestroyIcon(source) }
        guard let pixels = pixels(of: source, side: sampleSide),
              let coverage = coverage(bgra: pixels, side: sampleSide, target: size) else { return nil }
        let shade: UInt8 = light ? 0 : 255
        return makeIcon(size: size) { page in
            for pixel in 0..<(size * size) {
                page[pixel * 4] = shade
                page[pixel * 4 + 1] = shade
                page[pixel * 4 + 2] = shade
                page[pixel * 4 + 3] = coverage[pixel]
            }
        }
    }

    private static func bitmapInfo(side: Int) -> BITMAPINFO {
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(side)
        info.bmiHeader.biHeight = -LONG(side)
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)
        return info
    }

    /// The icon's own color bitmap, not drawn onto anything, so its alpha stays as the icon holds it.
    private static func pixels(of icon: HICON, side: Int) -> [UInt8]? {
        var iconInfo = ICONINFO()
        guard GetIconInfo(icon, &iconInfo) else { return nil }
        defer {
            if let mask = iconInfo.hbmMask { DeleteObject(UnsafeMutableRawPointer(mask)) }
            if let color = iconInfo.hbmColor { DeleteObject(UnsafeMutableRawPointer(color)) }
        }
        guard let color = iconInfo.hbmColor, let context = CreateCompatibleDC(nil) else { return nil }
        defer { DeleteDC(context) }
        var info = bitmapInfo(side: side)
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let lines = bytes.withUnsafeMutableBytes { buffer in
            GetDIBits(context, color, 0, UINT(side), buffer.baseAddress, &info, UINT(DIB_RGB_COLORS))
        }
        guard lines == Int32(side) else { return nil }
        guard stride(from: 3, to: bytes.count, by: 4).contains(where: { bytes[$0] != 0 }) else { return nil }
        return bytes
    }

    private static func makeIcon(size: Int, fill: (UnsafeMutablePointer<UInt8>) -> Void) -> HICON? {
        var info = bitmapInfo(side: size)
        var bits: UnsafeMutableRawPointer?
        guard let color = CreateDIBSection(nil, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return nil }
        defer { DeleteObject(UnsafeMutableRawPointer(color)) }
        fill(bits.bindMemory(to: UInt8.self, capacity: size * size * 4))
        let maskBytes = [UInt8](repeating: 0, count: ((size + 15) / 16) * 2 * size)
        guard let mask = maskBytes.withUnsafeBytes({ CreateBitmap(Int32(size), Int32(size), 1, 1, $0.baseAddress) })
        else { return nil }
        defer { DeleteObject(UnsafeMutableRawPointer(mask)) }
        var iconInfo = ICONINFO(fIcon: true, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: color)
        return CreateIconIndirect(&iconInfo)
    }
}
