import Foundation
import WinSDK

enum WindowsShortcutFiles {
    static func followed(_ files: [URL], toFolders: Bool = true) async -> [URL] {
        guard files.contains(where: isShortcut) else { return files }
        return await withCheckedContinuation { continuation in
            WindowsShellOpening.run {
                continuation.resume(returning: files.map { target(of: $0, orFolder: toFolders) ?? $0 })
            }
        }
    }

    private static func isShortcut(_ file: URL) -> Bool {
        file.pathExtension.lowercased() == "lnk" && !isElsewhere(file.nativePath)
    }

    private static func target(of file: URL, orFolder: Bool) -> URL? {
        guard isShortcut(file), let path = path(in: file), PathRules.windows.isAbsolute(path), !isElsewhere(path) else { return nil }
        let attributes = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES else { return nil }
        let isFolder = attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
        return isFolder && !orFolder ? nil : URL(filePath: path, directoryHint: isFolder ? .isDirectory : .notDirectory)
    }

    static func isElsewhere(_ path: String) -> Bool {
        guard !PathRules.windows.isNetworkOrDevice(path) else { return true }
        return "\(path.prefix(2))\\".withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) } == UINT(DRIVE_REMOTE)
    }

    private static func path(in file: URL) -> String? {
        withLink { link, stored in
            let isLoaded = file.nativePath.withCString(encodedAs: UTF16.self) {
                stored.pointee.lpVtbl.pointee.Load(stored, $0, DWORD(STGM_READ))
            }
            guard isLoaded >= 0 else { return nil }
            var path = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
            guard link.pointee.lpVtbl.pointee.GetPath(link, &path, Int32(path.count), nil, 0) == S_OK, path[0] != 0 else { return nil }
            return String(decoding: path.prefix { $0 != 0 }, as: UTF16.self)
        }
    }

    static func withLink<Answer>(_ body: (UnsafeMutablePointer<IShellLinkW>, UnsafeMutablePointer<IPersistFile>) -> Answer?) -> Answer? {
        var classID = GUID(Data1: 0x0002_1401, Data2: 0, Data3: 0, Data4: (0xC0, 0, 0, 0, 0, 0, 0, 0x46))
        var linkID = GUID(Data1: 0x0002_14F9, Data2: 0, Data3: 0, Data4: (0xC0, 0, 0, 0, 0, 0, 0, 0x46))
        var storedID = GUID(Data1: 0x0000_010B, Data2: 0, Data3: 0, Data4: (0xC0, 0, 0, 0, 0, 0, 0, 0x46))
        var created: UnsafeMutableRawPointer?
        guard CoCreateInstance(&classID, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &linkID, &created) >= 0,
              let link = created?.assumingMemoryBound(to: IShellLinkW.self) else { return nil }
        defer { _ = link.pointee.lpVtbl.pointee.Release(link) }
        var found: UnsafeMutableRawPointer?
        guard link.pointee.lpVtbl.pointee.QueryInterface(link, &storedID, &found) >= 0,
              let stored = found?.assumingMemoryBound(to: IPersistFile.self) else { return nil }
        defer { _ = stored.pointee.lpVtbl.pointee.Release(stored) }
        return body(link, stored)
    }
}
