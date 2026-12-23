import WinSDK

@MainActor
enum WebPageKeys {
    static var opensBehind: Bool { isDown(VK_CONTROL) && !isDown(VK_SHIFT) }

    private static func isDown(_ key: Int32) -> Bool { GetKeyState(key) < 0 }
}
