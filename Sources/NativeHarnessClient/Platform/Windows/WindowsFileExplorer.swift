import Foundation
import WinSDK
import YardletRemote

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

    static func openOrReveal(_ url: URL, refused: (@MainActor @Sendable () -> Void)? = nil) {
        if runs(url) { reveal(url) } else { open(url, refused: refused) }
    }

    static var program: String {
        var folder = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
        let length = GetWindowsDirectoryW(&folder, UINT(folder.count))
        guard length > 0, Int(length) < folder.count else { return "C:\\Windows\\explorer.exe" }
        return String(decoding: folder.prefix(Int(length)), as: UTF16.self) + "\\explorer.exe"
    }

    static func reveal(_ url: URL) {
        guard !QABackground.holds("showing \(url.lastPathComponent) in File Explorer") else { return }
        clearRefusal()
        guard let selection = selection(of: url) else { return refuse(.notShown, url) }
        WindowsShellOpening.run {
            let place = place(toReveal: url, exists: KeptFile.exists)
            let isShown = switch place {
            case .item: WindowsShellOpening.open(program, parameters: selection)
            case let .folder(folder): launch(folder) == DWORD(ERROR_SUCCESS)
            case .nothing: false
            }
            guard isShown else { return refuse(place == .nothing ? .gone : .notShown, url) }
            if case .folder = place {
                let words = Refusal.gone.words(url.lastPathComponent)
                Task { @MainActor in LocalRefusals.shared.tell(words, about: .opening) }
            }
        }
    }

    enum Refusal {
        case gone, notShown, notOpened

        func words(_ name: String) -> String {
            switch self {
            case .gone: L10n.format("%@ is no longer there. It was moved, renamed or deleted.", name)
            case .notShown: L10n.format("%@ could not be shown in File Explorer.", name)
            case .notOpened: L10n.format("%@ could not be opened in its app.", name)
            }
        }
    }

    private static func refuse(_ refusal: Refusal, _ url: URL) {
        let words = refusal.words(url.lastPathComponent)
        Task { @MainActor in WindowsBeep.refuse(words, about: .opening) }
    }

    private static func clearRefusal() {
        Task { @MainActor in LocalRefusals.shared.clear(.opening) }
    }

    enum Revealed: Equatable {
        case item, folder(URL), nothing
    }

    static func place(toReveal url: URL, exists: (URL) -> Bool) -> Revealed {
        guard !PathRules.current.isNetworkOrDevice(PathRules.current.path(of: url)), !exists(url) else { return .item }
        let folder = url.deletingLastPathComponent()
        return exists(folder) ? .folder(folder) : .nothing
    }

    static func selection(of url: URL) -> String? {
        let path = url.nativePath
        return path.utf8.contains(UInt8(ascii: "\"")) ? nil : "/select,\"\(path)\""
    }

    static func open(_ url: URL, refused: (@MainActor @Sendable () -> Void)? = nil) {
        guard !QABackground.holds("opening \(url.lastPathComponent)") else { return }
        clearRefusal()
        WindowsShellOpening.run {
            let isOpen = switch answer(to: launch(url), runs: runs(url)) {
            case .opened: true
            case .needsProgram: offerPrograms(for: url)
            case .refused: false
            }
            guard !isOpen else { return }
            guard let refused else { return refuse(refusal(toOpen: url, exists: KeptFile.exists), url) }
            Task { @MainActor in refused() }
        }
    }

    static func refusal(toOpen url: URL, exists: (URL) -> Bool) -> Refusal {
        place(toReveal: url, exists: exists) == .item ? .notOpened : .gone
    }

    enum Answer {
        case opened, needsProgram, refused
    }

    static func answer(to error: DWORD, runs: Bool) -> Answer {
        switch Int32(bitPattern: error) {
        case ERROR_SUCCESS, ERROR_CANCELLED: .opened
        case ERROR_NO_ASSOCIATION where !runs: .needsProgram
        default: .refused
        }
    }

    private static func offerPrograms(for url: URL) -> Bool {
        let cancelled = HRESULT(bitPattern: 0x8007_0000 | UInt32(ERROR_CANCELLED))
        return url.nativePath.withCString(encodedAs: UTF16.self) { path in
            var asked = OPENASINFO()
            asked.pcszFile = path
            asked.oaifInFlags = OPEN_AS_INFO_FLAGS(OAIF_ALLOW_REGISTRATION.rawValue | OAIF_EXEC.rawValue)
            let answer = SHOpenWithDialog(nil, &asked)
            return answer >= 0 || answer == cancelled
        }
    }

    private static func launch(_ url: URL) -> DWORD {
        guard let item = item(at: url) else { return DWORD(ERROR_FILE_NOT_FOUND) }
        defer { ILFree(item) }
        return "open".withCString(encodedAs: UTF16.self) { verb in
            var opening = SHELLEXECUTEINFOW()
            opening.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
            opening.fMask = ULONG(SEE_MASK_IDLIST | SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC)
            opening.lpVerb = verb
            opening.lpIDList = UnsafeMutableRawPointer(item)
            opening.nShow = SW_SHOWNORMAL
            return ShellExecuteExW(&opening) ? DWORD(ERROR_SUCCESS) : GetLastError()
        }
    }

    static func item(at url: URL) -> LPITEMIDLIST? {
        url.nativePath.withCString(encodedAs: UTF16.self) { ILCreateFromPathW($0) }
    }
}

extension HostFileOpening.Doors {
    static var thisPC: Self {
        Self(runs: WindowsFileExplorer.runs, open: { WindowsFileExplorer.open($0, refused: $1) },
             reveal: { WindowsFileExplorer.reveal($0) })
    }
}
