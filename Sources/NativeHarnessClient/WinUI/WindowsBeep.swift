import WinSDK

@MainActor
enum WindowsBeep {
    static func refuse() {
        guard !QABackground.holds("a beep") else { return }
        _ = MessageBeep(UINT(MB_OK))
    }
}
