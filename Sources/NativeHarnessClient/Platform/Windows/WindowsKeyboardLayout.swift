import WinSDK

enum WindowsKeyboardLayout {
    static func character(of key: Int32, shift: Bool, altGr: Bool = false) -> Character? {
        guard (0..<256).contains(key) else { return nil }
        let layout = GetKeyboardLayout(0), withoutSideEffects: UINT = 4
        var state = [BYTE](repeating: 0, count: 256)
        if shift { state[Int(VK_SHIFT)] = 0x80 }
        if altGr { for held in [VK_CONTROL, VK_MENU] { state[Int(held)] = 0x80 } }
        var units = [WCHAR](repeating: 0, count: 8)
        let code = MapVirtualKeyExW(UINT(key), UINT(MAPVK_VK_TO_VSC), layout)
        let count = ToUnicodeEx(UINT(key), code, &state, &units, Int32(units.count), withoutSideEffects, layout)
        let text = String(decoding: units.prefix(Int(abs(count))), as: UTF16.self)
        guard text.count == 1, let character = text.first,
              !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return character
    }
}
