import Foundation
import ucrt
import WinSDK
import YardletRemote

struct ScopedFiles {
    typealias Item = WindowsScopedFolder.Item

    let root: URL

    private var folder: WindowsScopedFolder { WindowsScopedFolder(root: root) }

    func isDirectory(_ path: [String]) -> Bool {
        guard let item = folder.open(path, directory: true) else { return false }
        CloseHandle(item.handle)
        return true
    }

    func isRegularFile(_ path: [String]) -> Bool {
        guard let item = folder.open(path, directory: false) else { return false }
        CloseHandle(item.handle)
        return true
    }

    func isAbsent(_ path: [String]) -> Bool {
        for (index, name) in path.enumerated() {
            guard WindowsScopedFolder.isPlainName(name) else { return false }
            let found = inFolder(Array(path.prefix(index))) { location -> Bool? in
                WindowsScopedFolder.child(location, name).withCString(encodedAs: UTF16.self) {
                    if GetFileAttributesW($0) != INVALID_FILE_ATTRIBUTES { return true }
                    return GetLastError() == DWORD(ERROR_FILE_NOT_FOUND) ? false : nil
                }
            }
            guard let found else { return false }
            if !found { return true }
        }
        return false
    }

    func directories(_ path: [String], limit: Int) throws -> [String] {
        try entries(path, limit: limit).filter(\.isDirectory).map(\.name)
    }

    func names(_ path: [String], limit: Int) throws -> [String] {
        try entries(path, limit: limit).map(\.name)
    }

    func openRegularFile(_ path: [String]) -> OpenFile? {
        guard let item = folder.open(path, directory: false) else { return nil }
        let descriptor = _open_osfhandle(intptr_t(bitPattern: item.handle), _O_RDONLY)
        guard descriptor >= 0 else {
            CloseHandle(item.handle)
            return nil
        }
        let information = item.information
        return OpenFile(handle: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true),
                        identity: .init(device: Int64(information.dwVolumeSerialNumber),
                                        inode: UInt64(information.nFileIndexHigh) << 32 | UInt64(information.nFileIndexLow)),
                        size: item.size)
    }

    func createPrivateFile(_ path: [String]) -> Bool {
        guard path.count >= 2, path.allSatisfy(Self.isPlainName) else { return false }
        let name = path[path.count - 1], folder = path[path.count - 2]
        let made = inFolder(Array(path.dropLast(2))) { parent -> Bool? in
            if let item = WindowsScopedFolder.openChild(folder, in: parent, directory: true) {
                CloseHandle(item.handle)
                return true
            }
            _ = WindowsScopedFolder.child(parent, folder).withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, nil) }
            guard let item = WindowsScopedFolder.openChild(folder, in: parent, directory: true) else { return false }
            CloseHandle(item.handle)
            return true
        }
        guard made == true else { return false }
        let created = inFolder(Array(path.dropLast())) { folder -> Bool? in
            let handle = WindowsScopedFolder.child(folder, name).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
            CloseHandle(handle)
            return true
        }
        return created == true
    }

    func inFolder<Value>(_ folders: [String], _ body: (String) throws -> Value?) rethrows -> Value? {
        try folder.inFolder(folders, body)
    }

    static func open(_ location: String, directory: Bool, asItself: Bool, access: DWORD = DWORD(GENERIC_READ),
                     fileSharing: DWORD = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)) -> Item? {
        WindowsScopedFolder.open(location, directory: directory, asItself: asItself, access: access, fileSharing: fileSharing)
    }

    static func isPlainName(_ name: String) -> Bool { WindowsScopedFolder.isPlainName(name) }

    private func entries(_ path: [String], limit: Int) throws -> [WindowsScopedFolder.Entry] {
        guard let entries = folder.entries(path, limit: limit) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
        }
        return entries
    }
}
