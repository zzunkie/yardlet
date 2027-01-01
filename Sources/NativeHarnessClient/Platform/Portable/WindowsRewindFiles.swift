#if os(Windows)
import Foundation
import WinSDK

enum WindowsRewindFiles {
    private static let onlyOnline = DWORD(FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_RECALL_ON_OPEN | FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS)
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
        let stamp = RewindFileStamp(size: size, modified: seconds(found.ftLastWriteTime), executable: false)
        return found.dwFileAttributes & onlyOnline == 0 ? .file(stamp) : .unreadable(stamp)
    }

    static func checkMayChange(_ url: URL) throws {
        let handle = wide(url) {
            CreateFileW($0, DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            throw WindowsFileOpening.failure(GetLastError(), .fileWriteUnknown, at: url.nativePath)
        }
        CloseHandle(handle)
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
