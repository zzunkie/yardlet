import Foundation
import WinSDK

enum FileLinks {
    private static let mountPoint: DWORD = 0xA000_0003
    private static let symbolicLink: DWORD = 0xA000_000C
    private static let setReparsePoint: DWORD = 0x0009_00A4
    private static let withoutPrivilege: DWORD = 0x2
    private static let toFolder: DWORD = 0x1

    static var linksFiles: Bool {
        let link = native(FileManager.default.temporaryDirectory.appending(path: "yardlet-link-\(UUID().uuidString)")
            .path(percentEncoded: false))
        guard makeSymbolicLink(at: link, to: link + ".target", flags: 0) else { return false }
        _ = link.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
        return true
    }

    static func destination(at path: String) -> String? {
        var found = WIN32_FIND_DATAW()
        let search = UndeletableFiles.extended(native(path)).withCString(encodedAs: UTF16.self) { FindFirstFileW($0, &found) }
        guard let search, search != INVALID_HANDLE_VALUE else { return nil }
        FindClose(search)
        guard found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0,
              [mountPoint, symbolicLink].contains(found.dwReserved0) else { return nil }
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""
    }

    static func identity(at path: String) -> FileIdentity {
        let handle = UndeletableFiles.extended(native(path)).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT) | DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            return [DWORD(ERROR_FILE_NOT_FOUND), DWORD(ERROR_PATH_NOT_FOUND)].contains(GetLastError()) ? .missing : .unknown
        }
        defer { CloseHandle(handle) }
        var found = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &found) else { return .unknown }
        return .file(volume: UInt64(found.dwVolumeSerialNumber),
                     number: UInt64(found.nFileIndexHigh) << 32 | UInt64(found.nFileIndexLow))
    }

    static func make(at path: String, to destination: String) throws {
        let path = native(path), target = native(destination)
        let attributes = target.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES else { throw failure(path) }
        if attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 {
            guard makeJunction(at: path, to: target) || makeSymbolicLink(at: path, to: target, flags: toFolder) else {
                throw failure(path)
            }
        } else if !makeSymbolicLink(at: path, to: target, flags: 0) {
            throw failure(path)
        }
    }

    static func remove(at path: String) -> Bool {
        UndeletableFiles.extended(native(path)).withCString(encodedAs: UTF16.self) { path in
            let attributes = GetFileAttributesW(path)
            guard attributes != INVALID_FILE_ATTRIBUTES, attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 else {
                return false
            }
            return attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 ? RemoveDirectoryW(path) : DeleteFileW(path)
        }
    }

    static func removeEmptyFolder(at path: String) -> Bool {
        WindowsFileOpening.extended(native(path)).withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }
    }

    private static func native(_ path: String) -> String { PathRules.current.nativePath(path) }

    private static func makeSymbolicLink(at path: String, to target: String, flags: DWORD) -> Bool {
        path.withCString(encodedAs: UTF16.self) { path in
            target.withCString(encodedAs: UTF16.self) { CreateSymbolicLinkW(path, $0, flags | withoutPrivilege) != 0 }
        }
    }

    private static func makeJunction(at path: String, to target: String) -> Bool {
        guard !target.hasPrefix("\\\\"), path.withCString(encodedAs: UTF16.self, { CreateDirectoryW($0, nil) }) else {
            return false
        }
        guard setJunction(at: path, to: target) else {
            let code = GetLastError()
            _ = path.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }
            SetLastError(code)
            return false
        }
        return true
    }

    private static func setJunction(at path: String, to target: String) -> Bool {
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT) | DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
        defer { CloseHandle(handle) }
        let substitute = Array(("\\??\\" + target).utf16), shown = Array(target.utf16)
        let names = [0, substitute.count * 2, substitute.count * 2 + 2, shown.count * 2].map { UInt16(clamping: $0) }
            + substitute + [0] + shown + [0]
        let words = [UInt16(mountPoint & 0xFFFF), UInt16(mountPoint >> 16), UInt16(clamping: names.count * 2), 0] + names
        var returned: DWORD = 0
        return words.withUnsafeBytes {
            DeviceIoControl(handle, setReparsePoint, UnsafeMutableRawPointer(mutating: $0.baseAddress), DWORD($0.count),
                            nil, 0, &returned, nil)
        }
    }

    private static func failure(_ path: String) -> CocoaError {
        CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path, "WindowsError": Int(GetLastError())])
    }
}
