import Foundation
import WinSDK

struct WindowsContrastColors: Equatable {
    let window: ThemeTone
    let text: ThemeTone
    let disabledText: ThemeTone
    let link: ThemeTone
    let highlight: ThemeTone
    let highlightText: ThemeTone

    var isDark: Bool { window.luminance < text.luminance }

    static var current: WindowsContrastColors? {
        var setting = HIGHCONTRASTW()
        setting.cbSize = UINT(MemoryLayout<HIGHCONTRASTW>.size)
        guard SystemParametersInfoW(UINT(SPI_GETHIGHCONTRAST), setting.cbSize, &setting, 0),
              setting.dwFlags & DWORD(HCF_HIGHCONTRASTON) != 0 else { return nil }
        return WindowsContrastColors(window: tone(COLOR_WINDOW), text: tone(COLOR_WINDOWTEXT),
                                     disabledText: tone(COLOR_GRAYTEXT), link: tone(COLOR_HOTLIGHT),
                                     highlight: tone(COLOR_HIGHLIGHT), highlightText: tone(COLOR_HIGHLIGHTTEXT))
    }

    private static func tone(_ part: Int32) -> ThemeTone {
        let color = GetSysColor(part)
        func share(_ shift: DWORD) -> Double { Double(color >> shift & 0xFF) / 255 }
        return ThemeTone(red: share(0), green: share(8), blue: share(16))
    }
}
