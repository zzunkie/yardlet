import Foundation
import WinSDK
import YardletAgentTools

@MainActor
enum WindowsVaultFiles {
    static let importKinds = ["csv", VaultBackup.fileExtension]
    static let pictureKinds = ["png", "jpg", "jpeg", "webp", "heic", "bmp", "gif", "tif", "tiff"]

    static func chooseImport(window: UInt64) async -> URL? {
#if DEBUG
        if let given { return given.first }
#endif
        return await WindowsFolderPicker.chooseFiles(window: window, title: L10n.string("Import"), kinds: importKinds)?.first
    }

    static func choosePictures(window: UInt64) async -> [URL] {
#if DEBUG
        if let given { return given }
#endif
        return await WindowsFolderPicker.chooseFiles(window: window, title: L10n.string("Import"), kinds: pictureKinds,
                                                     multiple: true) ?? []
    }

    static func chooseSavePlace(window: UInt64, title: String, name: String) async -> URL? {
#if DEBUG
        if let given { return given.first }
#endif
        return await WindowsFolderPicker.chooseSavePlace(window: window, title: title, name: name)
    }

#if DEBUG
    private static var given: [URL]? {
        guard let list = ProcessInfo.processInfo.environment["YARDLET_VAULT_QA_FILE"] else { return nil }
        let names = (try? String(contentsOf: URL(filePath: list), encoding: .utf8)) ?? ""
        return names.split(whereSeparator: \.isNewline).map { URL(filePath: String($0), directoryHint: .notDirectory) }
    }
#endif

    nonisolated static func write(_ data: Data, to file: URL) throws {
        do {
            try WindowsPrivateFolder.write(data, to: file.nativePath)
        } catch let UnixSocketError.system(_, code) {
            throw NotWritten(reason: words(DWORD(bitPattern: code)))
        }
    }

    struct NotWritten: Error, LocalizedError {
        var reason: String

        var errorDescription: String? { L10n.format("Yardlet couldn't write the file: %@", reason) }
    }

    nonisolated static func hidesFromCapture(_ window: UInt64, _ isHidden: Bool) {
        SetWindowDisplayAffinity(HWND(bitPattern: UInt(window)), DWORD(isHidden ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE))
    }

    nonisolated static func text(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) ?? "" }
        if let text = String(data: data, encoding: .utf8) { return text }
        return data.withUnsafeBytes { bytes in
            let start = bytes.bindMemory(to: CHAR.self).baseAddress, count = Int32(clamping: bytes.count)
            let size = MultiByteToWideChar(UINT(CP_ACP), 0, start, count, nil, 0)
            guard size > 0 else { return "" }
            var units = [WCHAR](repeating: 0, count: Int(size))
            let written = MultiByteToWideChar(UINT(CP_ACP), 0, start, count, &units, size)
            return String(decoding: units.prefix(Int(written)), as: UTF16.self)
        }
    }

    nonisolated private static func words(_ code: DWORD) -> String {
        var text = [WCHAR](repeating: 0, count: 512)
        let flags = DWORD(FORMAT_MESSAGE_FROM_SYSTEM) | DWORD(FORMAT_MESSAGE_IGNORE_INSERTS) | DWORD(FORMAT_MESSAGE_MAX_WIDTH_MASK)
        let count = FormatMessageW(flags, nil, code, 0, &text, DWORD(text.count), nil)
        let words = String(decoding: text.prefix(Int(count)), as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? "\(code)" : words
    }
}
