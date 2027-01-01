#if os(Windows)
import Foundation
import WinSDK

enum WindowsRewindFiles {
    private static let missing = [DWORD(ERROR_FILE_NOT_FOUND), DWORD(ERROR_PATH_NOT_FOUND)]

    static func kind(at url: URL) -> RewindFileSystem.Kind {
        var found = WIN32_FILE_ATTRIBUTE_DATA()
        let isFound = wide(url) { GetFileAttributesExW($0, GetFileExInfoStandard, &found) }
        guard isFound else { return missing.contains(GetLastError()) ? .missing : .unreadable(nil) }
        if found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0, FileLinks.destination(at: url.nativePath) != nil {
            return .symbolicLink
        }
        guard found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_DEVICE) == 0 else { return .other }
        let size = Int64(found.nFileSizeHigh) << 32 | Int64(found.nFileSizeLow)
        return .file(RewindFileStamp(size: size, modified: seconds(found.ftLastWriteTime), executable: false))
    }

    private static func seconds(_ time: FILETIME) -> Double {
        let ticks = Int64(time.dwHighDateTime) << 32 | Int64(time.dwLowDateTime)
        return Double(ticks - 116_444_736_000_000_000) / 10_000_000
    }

    private static func wide<Value>(_ url: URL, _ body: (UnsafePointer<WCHAR>) -> Value) -> Value {
        WindowsFileOpening.extended(url.nativePath).withCString(encodedAs: UTF16.self, body)
    }
}
#endif
