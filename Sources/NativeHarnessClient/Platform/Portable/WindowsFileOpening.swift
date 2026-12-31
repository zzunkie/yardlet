#if os(Windows)
import Foundation
import WinSDK
import YardletRemote

enum WindowsFileOpening {
    static let errorDomain = "org.swift.Foundation.WindowsError"
    private static let longestPlainPath = 247

    static func failure(_ code: DWORD, _ kind: CocoaError.Code, at path: String) -> CocoaError {
        let isMissing = code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND)
        return CocoaError(isMissing ? .fileReadNoSuchFile : kind, userInfo: [
            NSFilePathErrorKey: path, NSUnderlyingErrorKey: NSError(domain: errorDomain, code: Int(code))
        ])
    }

    static func checkIsFile(_ file: URL) throws {
        let path = file.nativePath
        let attributes = extended(path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES else { throw failure(GetLastError(), .fileReadUnknown, at: path) }
        guard attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 else { throw WorkspaceFileError.notAFile }
    }

    static func read(_ file: URL, inside root: URL?, atMost limit: (_ size: Int) -> Int) throws -> (data: Data, size: Int) {
        try checkIsFile(file)
        let path = file.nativePath
        guard let handle = open(path, access: DWORD(GENERIC_READ)), handle != INVALID_HANDLE_VALUE else {
            throw failure(GetLastError(), .fileReadUnknown, at: path)
        }
        defer { CloseHandle(handle) }
        if let root, path.utf16.count > longestPlainPath, !isInside(root, handle) { throw WorkspaceFileError.outsideWorkspace }
        var size = LARGE_INTEGER()
        guard GetFileType(handle) == DWORD(FILE_TYPE_DISK), GetFileSizeEx(handle, &size) else { throw WorkspaceFileError.notAFile }
        let count = Int(size.QuadPart)
        return (try contents(of: handle, upTo: limit(count), .fileReadUnknown, at: path), count)
    }

    private static func isInside(_ root: URL, _ handle: HANDLE) -> Bool {
        guard let folder = WindowsScopedFolder.open(root.nativePath, directory: true, asItself: false) else { return false }
        defer { CloseHandle(folder.handle) }
        guard let place = WindowsScopedFolder.finalPath(of: folder.handle), let path = WindowsScopedFolder.finalPath(of: handle) else {
            return false
        }
        return PathRules.windows.isStrictlyInside(path, folder: place)
    }

    static func contents(of handle: HANDLE, upTo count: Int, _ kind: CocoaError.Code, at path: String) throws -> Data {
        var data = Data()
        var block = [UInt8](repeating: 0, count: min(count, 1 << 20))
        while data.count < count {
            var read: DWORD = 0
            guard ReadFile(handle, &block, DWORD(min(count - data.count, block.count)), &read, nil) else {
                throw failure(GetLastError(), kind, at: path)
            }
            if read == 0 { break }
            data.append(contentsOf: block[..<Int(read)])
        }
        return data
    }

    static func makeForOutput(_ file: URL) throws -> FileHandle {
        let path = file.nativePath
        let handle = extended(path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                        DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_TEMPORARY), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw failure(GetLastError(), .fileWriteUnknown, at: path) }
        let descriptor = _open_osfhandle(intptr_t(bitPattern: handle), 0)
        guard descriptor >= 0 else {
            CloseHandle(handle)
            throw failure(DWORD(ERROR_TOO_MANY_OPEN_FILES), .fileWriteUnknown, at: path)
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func refusal(toChange file: URL) -> any Error {
        let path = file.nativePath
        let attributes = extended(path).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes == INVALID_FILE_ATTRIBUTES || attributes & DWORD(FILE_ATTRIBUTE_READONLY) == 0 else {
            return readOnly(file.lastPathComponent)
        }
        let handle = open(path, access: DWORD(GENERIC_WRITE))
        guard let handle, handle != INVALID_HANDLE_VALUE else { return failure(GetLastError(), .fileWriteUnknown, at: path) }
        CloseHandle(handle)
        return WorkspaceFileError.notWritable
    }

    static func readOnly(_ name: String) -> CocoaError {
        CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: L10n.format(
            "“%@” is read-only. Turn off Read-only in its properties in File Explorer, then save again.", name)])
    }

    private static func extended(_ path: String) -> String {
        path.utf16.count > longestPlainPath ? UndeletableFiles.extended(path) : path
    }

    private static func open(_ path: String, access: DWORD) -> HANDLE? {
        extended(path).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
    }
}
#endif
