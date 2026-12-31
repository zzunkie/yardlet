import Foundation
import WinSDK

enum WindowsRegistry {
    static func text(_ key: String, name: String = "", in root: HKEY? = HKEY_CURRENT_USER) -> String? {
        key.withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) { name -> String? in
                var size: DWORD = 0
                guard RegGetValueW(root, key, name, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == ERROR_SUCCESS,
                      size > 0 else { return nil }
                var buffer = [WCHAR](repeating: 0, count: Int(size) / 2 + 1)
                size = DWORD(buffer.count * 2)
                guard RegGetValueW(root, key, name, DWORD(RRF_RT_REG_SZ), nil, &buffer, &size) == ERROR_SUCCESS
                else { return nil }
                return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
            }
        }
    }

    static func set(_ text: String, of key: String, name: String = "") -> Bool {
        var words = Array(text.utf16) + [0]
        let size = DWORD(words.count * 2)
        let status = key.withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) {
                RegSetKeyValueW(HKEY_CURRENT_USER, key, name.isEmpty ? nil : $0, DWORD(REG_SZ), &words, size)
            }
        }
        return status == ERROR_SUCCESS
    }

    static func remove(_ key: String) -> LSTATUS {
        key.withCString(encodedAs: UTF16.self) { RegDeleteTreeW(HKEY_CURRENT_USER, $0) }
    }

    static func remove(name: String, of key: String) -> LSTATUS {
        key.withCString(encodedAs: UTF16.self) { key in
            name.withCString(encodedAs: UTF16.self) { RegDeleteKeyValueW(HKEY_CURRENT_USER, key, $0) }
        }
    }

    static func keys(of key: String, in root: HKEY?) -> [String] {
        var opened: HKEY?
        let status = key.withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(root, $0, 0, REGSAM(KEY_ENUMERATE_SUB_KEYS), &opened)
        }
        guard status == ERROR_SUCCESS, let opened else { return [] }
        defer { RegCloseKey(opened) }
        var names: [String] = []
        var name = [WCHAR](repeating: 0, count: 256)
        while true {
            var length = DWORD(name.count)
            guard RegEnumKeyExW(opened, DWORD(names.count), &name, &length, nil, nil, nil, nil) == ERROR_SUCCESS
            else { return names }
            names.append(String(decoding: name.prefix(Int(length)), as: UTF16.self))
        }
    }

    static func program(of command: String) -> String? {
        let command = command.trimmingCharacters(in: .whitespaces)
        if command.hasPrefix("\"") {
            let program = command.dropFirst().prefix { $0 != "\"" }
            return program.isEmpty ? nil : String(program)
        }
        guard let end = command.range(of: ".exe", options: .caseInsensitive)?.upperBound else { return nil }
        return String(command[..<end])
    }

    static func leadsNowhere(_ command: String,
                             exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.nativePath) }) -> Bool {
        guard let program = program(of: command), let drive = program.wholeMatch(of: /([A-Za-z]:)[\\\/].*/)?.1,
              "\(drive)\\".withCString(encodedAs: UTF16.self, { GetDriveTypeW($0) }) == UINT(DRIVE_FIXED) else { return false }
        return !exists(URL(filePath: program))
    }

    static func runs(_ command: String, from folder: URL?) -> Bool {
        guard let path = folder?.nativePath, !path.isEmpty, let program = program(of: command) else { return false }
        return program.lowercased().hasPrefix((path.hasSuffix("\\") ? path : path + "\\").lowercased())
    }
}
