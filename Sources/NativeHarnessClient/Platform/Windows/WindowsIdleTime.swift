import WinSDK

enum WindowsIdleTime {
    static var seconds: Double {
        var last = LASTINPUTINFO()
        last.cbSize = UINT(MemoryLayout<LASTINPUTINFO>.size)
        guard GetLastInputInfo(&last) else { return 0 }
        return Double(GetTickCount() &- last.dwTime) / 1000
    }
}
