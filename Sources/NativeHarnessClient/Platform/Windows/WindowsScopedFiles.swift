import Foundation
import ucrt
import WinSDK

struct ScopedFiles {
    let root: URL

    func isDirectory(_ path: [String]) -> Bool {
        guard let item = open(path, directory: true) else { return false }
        CloseHandle(item.handle)
        return true
    }

    func isRegularFile(_ path: [String]) -> Bool {
        guard let item = open(path, directory: false) else { return false }
        CloseHandle(item.handle)
        return true
    }

    func directories(_ path: [String], limit: Int) throws -> [String] {
        try entries(path, limit: limit).filter(\.isDirectory).map(\.name)
    }

    func names(_ path: [String], limit: Int) throws -> [String] {
        try entries(path, limit: limit).map(\.name)
    }

    func openRegularFile(_ path: [String]) -> OpenFile? {
        guard let item = open(path, directory: false) else { return nil }
        let descriptor = _open_osfhandle(intptr_t(bitPattern: item.handle), _O_RDONLY)
        guard descriptor >= 0 else {
            CloseHandle(item.handle)
            return nil
        }
        let information = item.information
        return OpenFile(handle: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true),
                        identity: .init(device: Int64(information.dwVolumeSerialNumber),
                                        inode: UInt64(information.nFileIndexHigh) << 32 | UInt64(information.nFileIndexLow)),
                        size: Int64(information.nFileSizeHigh) << 32 | Int64(information.nFileSizeLow))
    }

    struct Item {
        let handle: HANDLE
        let information: BY_HANDLE_FILE_INFORMATION
    }

    private func open(_ path: [String], directory: Bool) -> Item? {
        guard let last = path.last else {
            return directory ? Self.open(PathRules.windows.nativePath(of: root), directory: true, asItself: false) : nil
        }
        guard Self.isPlainName(last) else { return nil }
        return inFolder(Array(path.dropLast())) { Self.open($0 + "\\" + last, directory: directory, asItself: true) }
    }

    func createPrivateFile(_ path: [String]) -> Bool {
        guard path.count >= 2, path.allSatisfy(Self.isPlainName) else { return false }
        let name = path[path.count - 1], folder = path[path.count - 2]
        let made = inFolder(Array(path.dropLast(2))) { parent -> Bool? in
            let location = parent + "\\" + folder
            if let item = Self.open(location, directory: true, asItself: true) {
                CloseHandle(item.handle)
                return true
            }
            _ = location.withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, nil) }
            guard let item = Self.open(location, directory: true, asItself: true) else { return false }
            CloseHandle(item.handle)
            return true
        }
        guard made == true else { return false }
        let created = inFolder(Array(path.dropLast())) { folder -> Bool? in
            let handle = (folder + "\\" + name).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
            CloseHandle(handle)
            return true
        }
        return created == true
    }

    func inFolder<Value>(_ folders: [String], _ body: (String) throws -> Value?) rethrows -> Value? {
        guard folders.allSatisfy(Self.isPlainName),
              let top = Self.open(PathRules.windows.nativePath(of: root), directory: true, asItself: false) else {
            return nil
        }
        var held = [top.handle]
        defer { held.forEach { CloseHandle($0) } }
        guard var location = Self.finalPath(of: top.handle) else { return nil }
        for name in folders {
            location += "\\" + name
            guard let folder = Self.open(location, directory: true, asItself: true) else { return nil }
            held.append(folder.handle)
        }
        return try body(location)
    }

    static func open(_ location: String, directory: Bool, asItself: Bool, access: DWORD = DWORD(GENERIC_READ),
                     fileSharing: DWORD = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)) -> Item? {
        let share = directory ? DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE) : fileSharing
        let flags = DWORD((directory ? FILE_FLAG_BACKUP_SEMANTICS : 0) | (asItself ? FILE_FLAG_OPEN_REPARSE_POINT : 0))
        let handle = location.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, access, share, nil, DWORD(OPEN_EXISTING), flags, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        var information = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &information),
              !asItself || information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0,
              (information.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0) == directory,
              directory || GetFileType(handle) == DWORD(FILE_TYPE_DISK) else {
            CloseHandle(handle)
            return nil
        }
        return Item(handle: handle, information: information)
    }

    private static func finalPath(of handle: HANDLE) -> String? {
        var buffer = [WCHAR](repeating: 0, count: Int(MAX_PATH))
        var length = Int(GetFinalPathNameByHandleW(handle, &buffer, DWORD(buffer.count), DWORD(FILE_NAME_NORMALIZED)))
        if length >= buffer.count {
            buffer = [WCHAR](repeating: 0, count: length)
            length = Int(GetFinalPathNameByHandleW(handle, &buffer, DWORD(buffer.count), DWORD(FILE_NAME_NORMALIZED)))
        }
        guard length > 0, length < buffer.count else { return nil }
        return String(decoding: buffer[..<length], as: UTF16.self)
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.unicodeScalars.contains { $0.value < 32 || "\\/:*?\"<>|".unicodeScalars.contains($0) }
    }

    private struct Entry {
        let name: String
        let isDirectory: Bool
    }

    private func entries(_ path: [String], limit: Int) throws -> [Entry] {
        guard let item = open(path, directory: true) else { return [] }
        defer { CloseHandle(item.handle) }
        let size = 64 * 1_024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size + MemoryLayout<FILE_FULL_DIR_INFO>.stride,
                                                      alignment: MemoryLayout<FILE_FULL_DIR_INFO>.alignment)
        defer { buffer.deallocate() }
        let nameOffset = MemoryLayout<FILE_FULL_DIR_INFO>.offset(of: \.FileName)!
        var result: [Entry] = []
        while GetFileInformationByHandleEx(item.handle, FileFullDirectoryInfo, buffer, DWORD(size)) {
            var entry = buffer
            while true {
                let information = entry.load(as: FILE_FULL_DIR_INFO.self)
                let name = String(decoding: UnsafeBufferPointer(
                    start: (entry + nameOffset).assumingMemoryBound(to: WCHAR.self),
                    count: Int(information.FileNameLength) / MemoryLayout<WCHAR>.size), as: UTF16.self)
                if name != "." && name != ".." {
                    let attributes = information.FileAttributes
                    result.append(Entry(name: name, isDirectory: attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
                                            && attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0))
                    guard result.count <= limit else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
                    }
                }
                guard information.NextEntryOffset != 0 else { break }
                entry += Int(information.NextEntryOffset)
            }
        }
        return result
    }
}
