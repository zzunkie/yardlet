#if os(Windows)
import Foundation
import WinSDK
import YardletRemote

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

    static func wasMade(_ url: URL, after start: Date) -> Bool {
        var found = WIN32_FILE_ATTRIBUTE_DATA()
        guard wide(url, { GetFileAttributesExW($0, GetFileExInfoStandard, &found) }) else { return false }
        return seconds(found.ftCreationTime) >= start.timeIntervalSince1970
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

    static func replace(_ url: URL, with data: Data) throws {
        let attributes = wide(url) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES, attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 else {
            return try KeptFile.replace(url, with: data)
        }
        let staged = url.deletingLastPathComponent().appending(path: ".yardlet-rewind-\(Foundation.UUID().uuidString)",
                                                               directoryHint: .notDirectory)
        try KeptFile.replace(staged, with: data)
        defer { _ = wide(staged) { DeleteFileW($0) } }
        let isProtected = attributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0
        if isProtected { _ = wide(url) { SetFileAttributesW($0, attributes & kept & ~DWORD(FILE_ATTRIBUTE_READONLY)) } }
        defer { _ = wide(url) { SetFileAttributesW($0, attributes & kept == 0 ? DWORD(FILE_ATTRIBUTE_NORMAL) : attributes & kept) } }
        do {
            try KeptFile.patiently { try swap(staged, into: url) }
        } catch let error as CocoaError where !isHeld(error) {
            try KeptFile.replace(url, with: data)
        }
    }

    static func keep(_ data: Data, at staged: URL, as url: URL) throws {
        let handle = wide(staged) {
            CreateFileW($0, DWORD(GENERIC_WRITE) | DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE), nil, DWORD(CREATE_NEW),
                        DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            throw WindowsFileOpening.failure(GetLastError(), .fileWriteUnknown, at: staged.nativePath)
        }
        var refusal = write(data, to: handle)
        if refusal == nil { refusal = KeptFile.rename(handle, to: wide(url) { Array(UnsafeBufferPointer(start: $0, count: wcslen($0) + 1)) }) }
        CloseHandle(handle)
        guard let refusal else { return }
        _ = wide(staged) { DeleteFileW($0) }
        throw WindowsFileOpening.failure(refusal, .fileWriteUnknown, at: url.nativePath)
    }

    private static func write(_ data: Data, to handle: HANDLE) -> DWORD? {
        data.withUnsafeBytes { bytes in
            var start = 0
            while start < bytes.count {
                var count: DWORD = 0
                guard WriteFile(handle, bytes.baseAddress! + start, DWORD(min(bytes.count - start, 1 << 26)), &count, nil),
                      count > 0 else { return GetLastError() }
                start += Int(count)
            }
            return nil
        }
    }

    private static let kept = DWORD(FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM | FILE_ATTRIBUTE_ARCHIVE
        | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED)
    private static let holding = [ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION, ERROR_USER_MAPPED_FILE]

    private static func swap(_ staged: URL, into url: URL) throws {
        let isSwapped = wide(url) { target in
            wide(staged) { ReplaceFileW(target, $0, nil, DWORD(REPLACEFILE_IGNORE_MERGE_ERRORS), nil, nil) }
        }
        guard isSwapped else { throw WindowsFileOpening.failure(GetLastError(), .fileWriteUnknown, at: url.nativePath) }
    }

    private static func isHeld(_ error: CocoaError) -> Bool {
        guard let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return holding.contains { Int($0) == cause.code }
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
