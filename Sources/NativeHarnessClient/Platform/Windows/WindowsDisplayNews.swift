import Foundation
import WinSDK

@MainActor
enum WindowsDisplayNews {
    static let sessionDisplay = GUID(Data1: 0x2B84_C20E, Data2: 0xAD23, Data3: 0x4DDF,
                                     Data4: (0x93, 0xDB, 0x05, 0xFF, 0xBD, 0x7E, 0xFC, 0xA5))
    private static let valueOffset = MemoryLayout<GUID>.size + MemoryLayout<DWORD>.size

    static func follow(_ window: HWND) -> HPOWERNOTIFY? {
        var setting = sessionDisplay
        let news = RegisterPowerSettingNotification(UnsafeMutableRawPointer(window), &setting,
                                                    DWORD(DEVICE_NOTIFY_WINDOW_HANDLE))
        if news == nil { QAEventLog.shared.write("display: not followed, error \(GetLastError())") }
        return news
    }

    static func isOff(_ news: UnsafeRawPointer?) -> Bool? {
        guard let news else { return nil }
        let isDisplay = withUnsafeBytes(of: sessionDisplay) {
            $0.elementsEqual(UnsafeRawBufferPointer(start: news, count: $0.count))
        }
        guard isDisplay, news.loadUnaligned(fromByteOffset: MemoryLayout<GUID>.size, as: DWORD.self) >= 4 else { return nil }
        return news.loadUnaligned(fromByteOffset: valueOffset, as: DWORD.self) == 0
    }
}
