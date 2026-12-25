import Foundation
import WinSDK

enum WindowsFileExplorer {
    private static let textKinds: Set<String> = [
        "log", "json", "jsonl", "xml", "yaml", "yml", "toml", "ini", "diff", "patch", "css", "scss", "less", "swift", "c", "h", "cc",
        "cpp", "cxx", "hh", "hpp", "m", "mm", "cs", "java", "kt", "go", "rs", "ts", "tsx", "jsx", "vue", "sql", "proto", "graphql"
    ]

    static func runs(_ url: URL) -> Bool {
        let kind = url.pathExtension.lowercased()
        let isKnown = SessionRailContent.documentExtensions.contains(kind) || textKinds.contains(kind)
            || FileTypes.mediaKind(forExtension: kind) != nil
        guard !isKnown || ("." + kind).withCString(encodedAs: UTF16.self, { AssocIsDangerous($0) }) else { return false }
        return !DiskLook.isQuick(url) || !DiskLook.holdsFolder(url)
    }

    static func openOrReveal(_ url: URL) {
        if runs(url) { reveal(url) } else { open(url) }
    }

    static var program: String {
        var folder = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
        let length = GetWindowsDirectoryW(&folder, UINT(folder.count))
        guard length > 0, Int(length) < folder.count else { return "C:\\Windows\\explorer.exe" }
        return String(decoding: folder.prefix(Int(length)), as: UTF16.self) + "\\explorer.exe"
    }

    @discardableResult
    static func reveal(_ url: URL) -> Bool {
        guard !QABackground.holds("showing \(url.lastPathComponent) in File Explorer") else { return true }
        let selection = "/select,\"\(url.nativePath)\""
        let result = "open".withCString(encodedAs: UTF16.self) { verb in
            program.withCString(encodedAs: UTF16.self) { program in
                selection.withCString(encodedAs: UTF16.self) { parameters in
                    ShellExecuteW(nil, verb, program, parameters, nil, SW_SHOWNORMAL)
                }
            }
        }
        return Int(bitPattern: result) > 32
    }

    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard !QABackground.holds("opening \(url.lastPathComponent)") else { return true }
        guard !DiskLook.isQuick(url) else { return launch(url) }
        let thread = Thread {
            let started = CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue | COINIT_DISABLE_OLE1DDE.rawValue))
            defer { if started >= 0 { CoUninitialize() } }
            if !launch(url) { Task { @MainActor in WindowsBeep.refuse() } }
        }
        thread.start()
        return true
    }

    private static func launch(_ url: URL) -> Bool {
        guard let item = item(at: url) else { return false }
        defer { ILFree(item) }
        return "open".withCString(encodedAs: UTF16.self) { verb in
            var opening = SHELLEXECUTEINFOW()
            opening.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
            opening.fMask = ULONG(SEE_MASK_IDLIST | SEE_MASK_FLAG_NO_UI | (Thread.isMainThread ? 0 : SEE_MASK_NOASYNC))
            opening.lpVerb = verb
            opening.lpIDList = UnsafeMutableRawPointer(item)
            opening.nShow = SW_SHOWNORMAL
            return ShellExecuteExW(&opening)
        }
    }

    static func item(at url: URL) -> LPITEMIDLIST? {
        url.nativePath.withCString(encodedAs: UTF16.self) { ILCreateFromPathW($0) }
    }
}
