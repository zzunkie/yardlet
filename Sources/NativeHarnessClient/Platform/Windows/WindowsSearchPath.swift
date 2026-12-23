import Foundation
import WinSDK

enum SystemSearchPath {
    static var folders: [String] {
        let system = read(HKEY_LOCAL_MACHINE, #"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"#)
        let user = read(HKEY_CURRENT_USER, "Environment")
        return [system, user].compactMap(\.self).flatMap(ExecutableLookup.current.folders(in:))
    }

    private static func read(_ root: HKEY?, _ key: String) -> String? {
        let kind = DWORD(RRF_RT_REG_SZ)
        return key.withCString(encodedAs: UTF16.self) { key in
            "Path".withCString(encodedAs: UTF16.self) { name in
                var size: DWORD = 0
                guard RegGetValueW(root, key, name, kind, nil, nil, &size) == ERROR_SUCCESS else { return nil }
                var words = [WCHAR](repeating: 0, count: Int(size) / MemoryLayout<WCHAR>.size + 1)
                size = DWORD(words.count * MemoryLayout<WCHAR>.size)
                guard RegGetValueW(root, key, name, kind, nil, &words, &size) == ERROR_SUCCESS else { return nil }
                return String(decodingCString: words, as: UTF16.self)
            }
        }
    }
}
