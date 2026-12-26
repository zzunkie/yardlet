#if os(Windows)
import Foundation
import WinSDK

public struct WindowsScopedFolder: Sendable {
    public let rootPath: String

    public init(root: URL) {
        rootPath = PathRules.windows.nativePath(of: root)
    }

    public init(nativeRoot: String) {
        rootPath = nativeRoot
    }

    public struct Item {
        public let handle: HANDLE
        public let information: BY_HANDLE_FILE_INFORMATION

        public var size: Int64 { Int64(information.nFileSizeHigh) << 32 | Int64(information.nFileSizeLow) }
    }

    public struct Entry: Sendable {
        public let name: String
        public let attributes: DWORD
        public let tag: DWORD

        public var isLink: Bool { WindowsScopedFolder.isLink(attributes, tag: tag) }
        public var isDirectory: Bool { attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 && !isLink }
    }

    public static func isLink(_ attributes: DWORD, tag: DWORD) -> Bool {
        attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 && tag & 0x2000_0000 != 0
    }

    public func open(_ path: [String], directory: Bool) -> Item? {
        guard let last = path.last else {
            return directory ? Self.open(rootPath, directory: true, asItself: false) : nil
        }
        guard Self.isPlainName(last) else { return nil }
        return inFolder(Array(path.dropLast())) { location in
            Self.openChild(last, in: location, directory: directory)
        }
    }

    public static func openChild(_ name: String, in location: String, directory: Bool,
                                 access: DWORD = DWORD(GENERIC_READ),
                                 fileSharing: DWORD = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)) -> Item? {
        guard isPlainName(name),
              let item = open(child(location, name), directory: directory, asItself: true, access: access,
                              fileSharing: fileSharing) else { return nil }
        guard childFinalPath(of: item.handle, in: location) != nil else {
            CloseHandle(item.handle)
            SetLastError(DWORD(ERROR_SUCCESS))
            return nil
        }
        return item
    }

    public static func childFinalPath(of handle: HANDLE, in location: String) -> String? {
        guard let resolved = finalPath(of: handle),
              let relative = PathRules.windows.relativePath(of: resolved, in: location),
              !relative.isEmpty, !relative.contains("/") else { return nil }
        return resolved
    }

    public static func child(_ parent: String, _ name: String) -> String {
        parent.hasSuffix("\\") ? parent + name : parent + "\\" + name
    }

    public func inFolder<Value>(_ folders: [String], _ body: (String) throws -> Value?) rethrows -> Value? {
        guard folders.allSatisfy(Self.isPlainName), let top = Self.open(rootPath, directory: true, asItself: false) else {
            return nil
        }
        var held = [top.handle]
        defer { held.forEach { CloseHandle($0) } }
        guard var location = Self.finalPath(of: top.handle) else { return nil }
        for name in folders {
            guard let folder = Self.open(Self.child(location, name), directory: true, asItself: true) else { return nil }
            held.append(folder.handle)
            guard let resolved = Self.childFinalPath(of: folder.handle, in: location) else { return nil }
            location = resolved
        }
        return try body(location)
    }

    public func entries(_ path: [String], limit: Int) -> [Entry]? {
        guard let item = open(path, directory: true) else { return [] }
        defer { CloseHandle(item.handle) }
        return Self.entries(of: item.handle, limit: limit)
    }

    public static func open(_ location: String, directory: Bool, asItself: Bool, access: DWORD = DWORD(GENERIC_READ),
                            fileSharing: DWORD = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)) -> Item? {
        let share = directory ? DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE) : fileSharing
        let flags = DWORD((directory ? FILE_FLAG_BACKUP_SEMANTICS : 0) | (asItself ? FILE_FLAG_OPEN_REPARSE_POINT : 0))
        let handle = location.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, share, nil, DWORD(OPEN_EXISTING), flags, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        var information = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &information) else {
            CloseHandle(handle)
            return nil
        }
        if asItself, information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
            defer { CloseHandle(handle) }
            guard leadsNowhere(handle) else {
                SetLastError(DWORD(ERROR_SUCCESS))
                return nil
            }
            guard let item = open(location, directory: directory, asItself: false, access: access, fileSharing: fileSharing) else {
                return nil
            }
            guard isSameFile(item.information, information) else {
                CloseHandle(item.handle)
                SetLastError(DWORD(ERROR_SUCCESS))
                return nil
            }
            return item
        }
        guard (information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0) == directory,
              directory || GetFileType(handle) == DWORD(FILE_TYPE_DISK) else {
            CloseHandle(handle)
            SetLastError(DWORD(ERROR_SUCCESS))
            return nil
        }
        return Item(handle: handle, information: information)
    }

    private static func leadsNowhere(_ handle: HANDLE) -> Bool {
        var kind = FILE_ATTRIBUTE_TAG_INFO()
        return GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &kind, DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size))
            && !isLink(kind.FileAttributes, tag: kind.ReparseTag)
    }

    private static func isSameFile(_ one: BY_HANDLE_FILE_INFORMATION, _ other: BY_HANDLE_FILE_INFORMATION) -> Bool {
        one.dwVolumeSerialNumber == other.dwVolumeSerialNumber && one.nFileIndexHigh == other.nFileIndexHigh
            && one.nFileIndexLow == other.nFileIndexLow
    }

    public static func finalPath(of handle: HANDLE) -> String? {
        var buffer = [WCHAR](repeating: 0, count: Int(MAX_PATH))
        var length = Int(GetFinalPathNameByHandleW(handle, &buffer, DWORD(buffer.count), DWORD(FILE_NAME_NORMALIZED)))
        if length >= buffer.count {
            buffer = [WCHAR](repeating: 0, count: length)
            length = Int(GetFinalPathNameByHandleW(handle, &buffer, DWORD(buffer.count), DWORD(FILE_NAME_NORMALIZED)))
        }
        guard length > 0, length < buffer.count else { return nil }
        return String(decoding: buffer[..<length], as: UTF16.self)
    }

    static func finalPath(of path: String) -> String? {
        let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, 0, share, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(handle) }
        return finalPath(of: handle).map(plainPath)
    }

    static func isOnMappedDrive(_ path: String) -> Bool {
        guard let drive = PathRules.windows.names(path).first(where: { !$0.isEmpty }), drive.hasSuffix(":") else { return false }
        return "\(drive)\\".withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) } == UINT(DRIVE_REMOTE)
    }

    public static func plainPath(_ final: String) -> String {
        if final.hasPrefix(#"\\?\UNC\"#) { return #"\\"# + final.dropFirst(8) }
        if final.hasPrefix(#"\\?\"#) { return String(final.dropFirst(4)) }
        return final
    }

    public static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !PathRules.isReadAsAnotherNameOnWindows(name)
            && !name.unicodeScalars.contains { $0.value < 32 || "\\/:*?\"<>|".unicodeScalars.contains($0) }
    }

    public static func entries(of handle: HANDLE, limit: Int) -> [Entry]? {
        let size = 64 * 1_024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size + MemoryLayout<FILE_FULL_DIR_INFO>.stride,
                                                      alignment: MemoryLayout<FILE_FULL_DIR_INFO>.alignment)
        defer { buffer.deallocate() }
        let nameOffset = MemoryLayout<FILE_FULL_DIR_INFO>.offset(of: \.FileName)!
        var result: [Entry] = []
        while GetFileInformationByHandleEx(handle, FileFullDirectoryInfo, buffer, DWORD(size)) {
            var entry = buffer
            while true {
                let information = entry.load(as: FILE_FULL_DIR_INFO.self)
                let name = String(decoding: UnsafeBufferPointer(
                    start: (entry + nameOffset).assumingMemoryBound(to: WCHAR.self),
                    count: Int(information.FileNameLength) / MemoryLayout<WCHAR>.size), as: UTF16.self)
                if name != "." && name != ".." {
                    result.append(Entry(name: name, attributes: information.FileAttributes, tag: information.EaSize))
                    guard result.count <= limit else { return nil }
                }
                guard information.NextEntryOffset != 0 else { break }
                entry += Int(information.NextEntryOffset)
            }
        }
        return result
    }
}
#endif
