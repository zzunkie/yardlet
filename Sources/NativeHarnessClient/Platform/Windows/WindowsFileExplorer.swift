import Foundation
import WinSDK

enum WindowsFileExplorer {
    private static let textKinds: Set<String> = [
        "log", "json", "jsonl", "xml", "yaml", "yml", "toml", "ini", "diff", "patch", "css", "scss", "less", "swift", "c", "h", "cc",
        "cpp", "cxx", "hh", "hpp", "m", "mm", "cs", "java", "kt", "go", "rs", "ts", "tsx", "jsx", "vue", "sql", "proto", "graphql"
    ]

    static func runs(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.nativePath, isDirectory: &isFolder), isFolder.boolValue {
            return false
        }
        let kind = url.pathExtension.lowercased()
        let isKnown = SessionRailContent.documentExtensions.contains(kind) || textKinds.contains(kind)
            || FileTypes.mediaKind(forExtension: kind) != nil
        return !isKnown || ("." + kind).withCString(encodedAs: UTF16.self) { AssocIsDangerous($0) }
    }

    static func openOrReveal(_ url: URL) {
        if runs(url) { reveal(url) } else { open(url) }
    }

    @discardableResult
    static func reveal(_ url: URL) -> Bool {
        guard !QABackground.holds("showing \(url.lastPathComponent) in File Explorer") else { return true }
        let selection = "/select,\"\(url.nativePath)\""
        let result = "open".withCString(encodedAs: UTF16.self) { verb in
            "explorer.exe".withCString(encodedAs: UTF16.self) { program in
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
        guard let item = item(at: url) else { return false }
        defer { ILFree(item) }
        return "open".withCString(encodedAs: UTF16.self) { verb in
            var opening = SHELLEXECUTEINFOW()
            opening.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
            opening.fMask = ULONG(SEE_MASK_IDLIST | SEE_MASK_FLAG_NO_UI)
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
