import WinSDK

enum WindowsErrorBoxes {
    private static let left = UINT(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX)

    static func leaveOut() { SetErrorMode(GetErrorMode() | left) }

    static var areLeftOut: Bool { GetErrorMode() & left == left }
}
