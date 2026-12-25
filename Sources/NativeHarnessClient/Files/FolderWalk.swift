import Foundation
#if os(Windows)
import WinSDK
#endif

struct WalkedItem {
    let url: URL
    var isFolder = false
    var isFile = false
    var isLink = false
}

struct UnreachableFolder: LocalizedError {
    let folder: URL

    var errorDescription: String? {
        let path = PathRules.current.withoutTrailingSlash(folder.nativePath)
        return DiskLook.isQuick(folder) ? L10n.format("The folder %@ is no longer there.", path)
            : L10n.format("The folder %@ can't be reached now.", path)
    }
}

#if os(Windows)
final class FolderWalk {
    private var waiting: [WalkedItem] = []
    private var entered: URL?

    init?(_ root: URL, reading keys: Set<URLResourceKey>, options: FileManager.DirectoryEnumerationOptions = []) {
        guard DiskLook.holdsFolder(root) else { return nil }
        entered = root
    }

    func next() -> WalkedItem? {
        if let entered { waiting += Self.items(in: entered).reversed() }
        let item = waiting.popLast()
        entered = item.flatMap { $0.isFolder && !$0.isLink ? $0.url : nil }
        return item
    }

    func skipDescendants() { entered = nil }

    func path(of item: WalkedItem, in root: URL) -> String? {
        item.isLink ? nil : PathRules.current.relativePath(of: item.url, in: root)
    }

    private static func items(in folder: URL) -> [WalkedItem] {
        var found = WIN32_FIND_DATAW()
        let path = PathRules.current.withoutTrailingSlash(folder.nativePath)
        let search = UndeletableFiles.extended(path + (path.hasSuffix("\\") ? "*" : "\\*")).withCString(encodedAs: UTF16.self) {
            FindFirstFileExW($0, FindExInfoBasic, &found, FindExSearchNameMatch, nil, DWORD(FIND_FIRST_EX_LARGE_FETCH))
        }
        guard let search, search != INVALID_HANDLE_VALUE else { return [] }
        defer { FindClose(search) }
        var items: [WalkedItem] = []
        repeat {
            let name = withUnsafeBytes(of: found.cFileName) {
                String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
            }
            guard name != ".", name != ".." else { continue }
            let isFolder = found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            let isLink = found.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 && found.dwReserved0 & 0x2000_0000 != 0
            items.append(WalkedItem(url: folder.appending(path: name, directoryHint: isFolder ? .isDirectory : .notDirectory),
                                    isFolder: isFolder, isFile: !isFolder && !isLink, isLink: isLink))
        } while FindNextFileW(search, &found)
        return items
    }
}
#else
final class FolderWalk {
    private let keys: Set<URLResourceKey>
    private let enumerator: FileManager.DirectoryEnumerator

    init?(_ root: URL, reading keys: Set<URLResourceKey>, options: FileManager.DirectoryEnumerationOptions = []) {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: options,
                                                              errorHandler: { _, _ in true }) else { return nil }
        self.keys = keys
        self.enumerator = enumerator
    }

    func next() -> WalkedItem? {
        guard let url = enumerator.nextObject() as? URL else { return nil }
        let values = try? url.resourceValues(forKeys: keys)
        return WalkedItem(url: url, isFolder: values?.isDirectory == true, isFile: values?.isRegularFile == true,
                          isLink: values?.isSymbolicLink == true)
    }

    func skipDescendants() { enumerator.skipDescendants() }

    func path(of item: WalkedItem, in root: URL) -> String? { nil }
}
#endif
