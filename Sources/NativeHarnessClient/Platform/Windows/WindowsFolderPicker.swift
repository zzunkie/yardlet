import Foundation
import WinSDK

enum WindowsFolderPicker {
    @MainActor
    static func chooseFolder(window: UInt64, title: String) -> URL? {
        choose(window: window, title: title, folders: true, multiple: false)?.first
    }

    @MainActor
    static func chooseFile(window: UInt64, title: String, kind: String? = nil) -> URL? {
        choose(window: window, title: title, folders: false, multiple: false, kind: kind)?.first
    }

    @MainActor
    static func chooseItems(window: UInt64, title: String, folders: Bool) -> [URL]? {
        choose(window: window, title: title, folders: folders, multiple: true)
    }

    @MainActor
    static func chooseSavePlace(window: UInt64, title: String, name: String) -> URL? {
        var classID = GUID(Data1: 0xC0B4_E2F3, Data2: 0xBA21, Data3: 0x4773,
                           Data4: (0x8D, 0xBA, 0x33, 0x5E, 0xC9, 0x46, 0xEB, 0x8B))
        var interfaceID = GUID(Data1: 0x84BC_CD23, Data2: 0x5FDE, Data3: 0x4CDB,
                               Data4: (0xAE, 0xA4, 0xAF, 0x64, 0xB8, 0x3D, 0x78, 0xAB))
        var created: UnsafeMutableRawPointer?
        guard CoCreateInstance(&classID, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &interfaceID, &created) >= 0,
              let dialog = created?.assumingMemoryBound(to: IFileSaveDialog.self) else { return nil }
        let calls = dialog.pointee.lpVtbl.pointee
        defer { _ = calls.Release(dialog) }

        var options: FILEOPENDIALOGOPTIONS = 0
        _ = calls.GetOptions(dialog, &options)
        _ = calls.SetOptions(dialog, options | FILEOPENDIALOGOPTIONS(FOS_FORCEFILESYSTEM.rawValue)
            | FILEOPENDIALOGOPTIONS(FOS_OVERWRITEPROMPT.rawValue))
        title.withCString(encodedAs: UTF16.self) { _ = calls.SetTitle(dialog, $0) }
        name.withCString(encodedAs: UTF16.self) { _ = calls.SetFileName(dialog, $0) }
        let kind = (name as NSString).pathExtension
        "\(kind.uppercased()) (*.\(kind))".withCString(encodedAs: UTF16.self) { words in
            "*.\(kind)".withCString(encodedAs: UTF16.self) { pattern in
                var type = COMDLG_FILTERSPEC(pszName: words, pszSpec: pattern)
                _ = calls.SetFileTypes(dialog, 1, &type)
            }
        }
        kind.withCString(encodedAs: UTF16.self) { _ = calls.SetDefaultExtension(dialog, $0) }
        guard calls.Show(dialog, HWND(bitPattern: UInt(window))) >= 0 else { return nil }

        var item: UnsafeMutablePointer<IShellItem>?
        guard calls.GetResult(dialog, &item) >= 0, let item else { return nil }
        defer { _ = item.pointee.lpVtbl.pointee.Release(item) }
        return path(of: item).map { URL(filePath: $0, directoryHint: .notDirectory) }
    }

    private static func path(of item: UnsafeMutablePointer<IShellItem>) -> String? {
        var path: PWSTR?
        guard item.pointee.lpVtbl.pointee.GetDisplayName(item, SIGDN_FILESYSPATH, &path) >= 0, let path else { return nil }
        defer { CoTaskMemFree(path) }
        return String(decodingCString: path, as: UTF16.self)
    }

    @MainActor
    private static func choose(window: UInt64, title: String, folders: Bool, multiple: Bool, kind: String? = nil) -> [URL]? {
        var classID = GUID(Data1: 0xDC1C_5A9C, Data2: 0xE88A, Data3: 0x4DDE,
                           Data4: (0xA5, 0xA1, 0x60, 0xF8, 0x2A, 0x20, 0xAE, 0xF7))
        var interfaceID = GUID(Data1: 0xD57C_7288, Data2: 0xD4AD, Data3: 0x4768,
                               Data4: (0xBE, 0x02, 0x9D, 0x96, 0x95, 0x32, 0xD9, 0x60))
        var created: UnsafeMutableRawPointer?
        guard CoCreateInstance(&classID, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &interfaceID, &created) >= 0,
              let dialog = created?.assumingMemoryBound(to: IFileOpenDialog.self) else { return nil }
        let calls = dialog.pointee.lpVtbl.pointee
        defer { _ = calls.Release(dialog) }

        var options: FILEOPENDIALOGOPTIONS = 0
        _ = calls.GetOptions(dialog, &options)
        options |= FILEOPENDIALOGOPTIONS(FOS_FORCEFILESYSTEM.rawValue)
        if folders { options |= FILEOPENDIALOGOPTIONS(FOS_PICKFOLDERS.rawValue) }
        if multiple { options |= FILEOPENDIALOGOPTIONS(FOS_ALLOWMULTISELECT.rawValue) }
        _ = calls.SetOptions(dialog, options)
        title.withCString(encodedAs: UTF16.self) { _ = calls.SetTitle(dialog, $0) }
        if let kind {
            "\(kind.uppercased()) (*.\(kind))".withCString(encodedAs: UTF16.self) { words in
                "*.\(kind)".withCString(encodedAs: UTF16.self) { pattern in
                    var type = COMDLG_FILTERSPEC(pszName: words, pszSpec: pattern)
                    _ = calls.SetFileTypes(dialog, 1, &type)
                }
            }
        }
        guard calls.Show(dialog, HWND(bitPattern: UInt(window))) >= 0 else { return nil }

        var results: UnsafeMutablePointer<IShellItemArray>?
        guard calls.GetResults(dialog, &results) >= 0, let results else { return nil }
        let list = results.pointee.lpVtbl.pointee
        defer { _ = list.Release(results) }
        var count: DWORD = 0
        guard list.GetCount(results, &count) >= 0 else { return nil }
        var urls: [URL] = []
        for index in 0..<count {
            var item: UnsafeMutablePointer<IShellItem>?
            guard list.GetItemAt(results, index, &item) >= 0, let item else { continue }
            defer { _ = item.pointee.lpVtbl.pointee.Release(item) }
            guard let path = path(of: item) else { continue }
            urls.append(URL(filePath: path, directoryHint: folders ? .isDirectory : .notDirectory))
        }
        return urls
    }
}
