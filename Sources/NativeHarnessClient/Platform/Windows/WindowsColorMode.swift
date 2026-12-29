import Foundation
import WinSDK

enum WindowsColorMode {
    static var taskbarIsLight: Bool { (value("SystemUsesLightTheme") ?? 0) != 0 }
    static var appsAreLight: Bool { (value("AppsUseLightTheme") ?? 1) != 0 }

    static func menusFollowApps() {
        useDarkMenus(!appsAreLight && WindowsContrastColors.current == nil)
    }

    @discardableResult
    static func useDarkMenus(_ isDark: Bool) -> Bool? {
        guard let menus else { return nil }
        let before = menus.setMode(isDark ? forcedDark : usual)
        menus.flush()
        return before == forcedDark
    }

    private typealias SetMode = @convention(c) (Int32) -> Int32
    private typealias Flush = @convention(c) () -> Void
    private static let usual: Int32 = 0
    private static let forcedDark: Int32 = 2

    private static let menus: (setMode: SetMode, flush: Flush)? = {
        guard let library = "uxtheme.dll".withCString(encodedAs: UTF16.self, {
            LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
        }), let setMode = GetProcAddress(library, UnsafePointer(bitPattern: 135)),
              let flush = GetProcAddress(library, UnsafePointer(bitPattern: 136)) else { return nil }
        return (unsafeBitCast(setMode, to: SetMode.self), unsafeBitCast(flush, to: Flush.self))
    }()

    private static func value(_ name: String) -> DWORD? {
        var value: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        let read = "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize".withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) { name in
                RegGetValueW(HKEY_CURRENT_USER, key, name, DWORD(RRF_RT_REG_DWORD), nil, &value, &size)
            }
        }
        return read == ERROR_SUCCESS ? value : nil
    }
}
