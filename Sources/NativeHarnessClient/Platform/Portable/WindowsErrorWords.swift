#if os(Windows)
import Foundation
import WinSDK

enum WindowsErrorWords {
    static func sentence(_ code: DWORD, about name: String? = nil) -> String {
        if let words = known(code, about: name) { return words }
        let words = of(code) ?? L10n.format("Windows couldn't do this (error %lld).", Int64(code))
        return name.map { "“\($0)”: \(words)" } ?? words
    }

    static func known(_ code: DWORD, about name: String?) -> String? {
        switch Int32(bitPattern: code) {
        case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND: missing(name)
        case ERROR_ACCESS_DENIED: refused(name)
        case ERROR_HANDLE_DISK_FULL, ERROR_DISK_FULL: full
        case ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION, ERROR_CLOUD_FILE_IN_USE:
            name.map { L10n.format("Another program has “%@” open. Close it there, then try again.", $0) }
        case ERROR_FILENAME_EXCED_RANGE:
            name.map { L10n.format("The path of “%@” is too long for Windows. Move it to a folder with a shorter path.", $0) }
        case ERROR_CLOUD_FILE_PROVIDER_NOT_RUNNING, ERROR_CLOUD_FILE_PROVIDER_TERMINATED:
            name.map {
                L10n.format("“%@” is only in the cloud, and the app that syncs it, such as OneDrive, isn't running. Start that app, then try again.",
                            $0)
            }
        case ERROR_CLOUD_FILE_AUTHENTICATION_FAILED, ERROR_CLOUD_FILE_NETWORK_UNAVAILABLE, ERROR_CLOUD_FILE_UNSUCCESSFUL,
             ERROR_CLOUD_FILE_REQUEST_ABORTED, ERROR_CLOUD_FILE_ACCESS_DENIED, ERROR_CLOUD_FILE_REQUEST_CANCELED,
             ERROR_CLOUD_FILE_REQUEST_TIMEOUT:
            name.map {
                L10n.format("“%@” is kept in the cloud and couldn't be downloaded. Check your internet connection and the app that syncs it, such as OneDrive.",
                            $0)
            }
        case ERROR_BAD_EXE_FORMAT, ERROR_EXE_MACHINE_TYPE_MISMATCH:
            name.map { L10n.format("“%@” can't run on this PC. It is damaged or made for another kind of processor.", $0) }
                ?? L10n.string("This program can't run on this PC. It is damaged or made for another kind of processor.")
        case ERROR_VIRUS_INFECTED, ERROR_VIRUS_DELETED:
            name.map { L10n.format("Virus protection blocked “%@”. If you trust it, allow it in Windows Security or your antivirus app.", $0) }
                ?? L10n.string("Virus protection blocked this file. If you trust it, allow it in Windows Security or your antivirus app.")
        case ERROR_ACCESS_DISABLED_NO_SAFER_UI_BY_POLICY, ERROR_ACCESS_DISABLED_BY_POLICY, ERROR_SYSTEM_INTEGRITY_POLICY_VIOLATION:
            name.map { L10n.format("A security policy of this PC blocks “%@”. Ask whoever manages this PC to allow it.", $0) }
                ?? L10n.string("A security policy of this PC blocks this program. Ask whoever manages this PC to allow it.")
        default: nil
        }
    }

    static func missing(_ name: String?) -> String {
        name.map { L10n.format("“%@” doesn't exist.", $0) } ?? L10n.string("The file or folder doesn't exist.")
    }

    static func refused(_ name: String?) -> String {
        name.map { L10n.format("Windows doesn't allow access to “%@”. Another program may have it open.", $0) }
            ?? L10n.string("Windows doesn't allow access to this file. Another program may have it open.")
    }

    static var full: String { L10n.string("There isn't enough space on the disk.") }

    private static let languages: [String: DWORD] = ["en": 0x0409, "ja": 0x0411, "ko": 0x0412, "zh-Hans": 0x0804]

    static func of(_ code: DWORD) -> String? {
        let shown = L10n.shownLocalization.flatMap { languages[$0] }
        return shown.flatMap { of(code, language: $0) } ?? of(code, language: 0)
    }

    private static func of(_ code: DWORD, language: DWORD) -> String? {
        var text = [WCHAR](repeating: 0, count: 512)
        let isWinHTTP = (12_000..<13_000).contains(code)
        let library = isWinHTTP ? "winhttp.dll".withCString(encodedAs: UTF16.self) { GetModuleHandleW($0) } : nil
        let flags = DWORD(FORMAT_MESSAGE_IGNORE_INSERTS) | DWORD(FORMAT_MESSAGE_MAX_WIDTH_MASK)
            | DWORD(library == nil ? FORMAT_MESSAGE_FROM_SYSTEM : FORMAT_MESSAGE_FROM_HMODULE)
        let count = FormatMessageW(flags, library, code, language, &text, DWORD(text.count), nil)
        let words = String(decoding: text.prefix(Int(count)), as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty || words.contains("%1") ? nil : words
    }
}
#endif
