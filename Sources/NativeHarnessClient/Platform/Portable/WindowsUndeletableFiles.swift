#if os(Windows)
import Dispatch
import Foundation
import WinSDK
import YardletRemote

enum UndeletableFiles {
    private static let attempts = 4
    private static let pause = Swift.Duration.milliseconds(500)
    private static let folderAccess = DWORD(DELETE)
    private static let fileAccess = DWORD(DELETE) | DWORD(GENERIC_WRITE)

    static func first(in folder: URL) async -> String? {
        let root = folder.nativePath
        for attempt in 1...attempts {
            guard let found = await search(root) else { return nil }
            if attempt == attempts { return found }
            try? await Task.sleep(for: pause)
        }
        return nil
    }

    private static func search(_ root: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: find(in: extended(root))) }
        }
    }

    static func extended(_ path: String) -> String {
        if path.hasPrefix("\\\\?\\") { return path }
        return path.hasPrefix("\\\\") ? "\\\\?\\UNC\\" + path.dropFirst(2) : "\\\\?\\" + path
    }

    static func removeLinks(leftIn folder: URL) {
        let path = extended(folder.nativePath)
        let attributes = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES, attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0 else { return }
        removeLinks(in: path)
    }

    private static func removeLinks(in folder: String) {
        var found = WIN32_FIND_DATAW()
        let search = (folder + "\\*").withCString(encodedAs: UTF16.self) {
            FindFirstFileExW($0, FindExInfoBasic, &found, FindExSearchNameMatch, nil, 0)
        }
        guard let search, search != INVALID_HANDLE_VALUE else { return }
        var left: [(path: String, isFolder: Bool, isLink: Bool)] = []
        repeat {
            let name = Self.name(of: found)
            guard name != ".", name != ".." else { continue }
            left.append((folder + "\\" + name, found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0,
                         WindowsScopedFolder.isLink(found.dwFileAttributes, tag: found.dwReserved0)))
        } while FindNextFileW(search, &found)
        FindClose(search)
        for item in left {
            switch (item.isLink, item.isFolder) {
            case (true, true): _ = item.path.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }
            case (true, false): _ = item.path.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
            case (false, true): removeLinks(in: item.path)
            case (false, false): continue
            }
        }
        _ = folder.withCString(encodedAs: UTF16.self) { RemoveDirectoryW($0) }
    }

    private static func name(of found: WIN32_FIND_DATAW) -> String {
        withUnsafeBytes(of: found.cFileName) {
            String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
        }
    }

    private static func find(in root: String) -> String? {
        var folders = [root]
        while let folder = folders.popLast() {
            var found = WIN32_FIND_DATAW()
            let search = (folder + "\\*").withCString(encodedAs: UTF16.self) {
                FindFirstFileExW($0, FindExInfoBasic, &found, FindExSearchNameMatch, nil, DWORD(FIND_FIRST_EX_LARGE_FETCH))
            }
            guard let search, search != INVALID_HANDLE_VALUE else { return shown(folder, in: root) }
            defer { FindClose(search) }
            repeat {
                let name = Self.name(of: found)
                guard name != ".", name != ".." else { continue }
                let path = folder + "\\" + name
                let isFolder = found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
                guard canDelete(path, isFolder: isFolder) else { return shown(path, in: root) }
                if isFolder, !WindowsScopedFolder.isLink(found.dwFileAttributes, tag: found.dwReserved0) { folders.append(path) }
            } while FindNextFileW(search, &found)
        }
        return nil
    }

    private static func shown(_ path: String, in root: String) -> String {
        path == root ? String(root.split(separator: "\\").last ?? "") : String(path.dropFirst(root.count + 1))
    }

    private static func canDelete(_ path: String, isFolder: Bool) -> Bool {
        if !isFolder {
            switch open(path, fileAccess) {
            case DWORD(ERROR_SUCCESS): return true
            case DWORD(ERROR_SHARING_VIOLATION): return false
            default: break
            }
        }
        return [ERROR_SUCCESS, ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND].map { DWORD($0) }
            .contains(open(path, folderAccess))
    }

    private static func open(_ path: String, _ access: DWORD) -> DWORD {
        path.withCString(encodedAs: UTF16.self) {
            let handle = CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                                     DWORD(OPEN_EXISTING),
                                     DWORD(FILE_FLAG_OPEN_REPARSE_POINT) | DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
            guard let handle, handle != INVALID_HANDLE_VALUE else { return GetLastError() }
            CloseHandle(handle)
            return DWORD(ERROR_SUCCESS)
        }
    }
}
#endif
