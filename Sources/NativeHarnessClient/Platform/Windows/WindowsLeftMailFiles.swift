import Foundation
import WinSDK

enum WindowsLeftMailFiles {
    static let age: TimeInterval = 3 * 24 * 3600
    private static let startPause: Duration = .seconds(60)
    private static let pause: Duration = .seconds(24 * 3600)

    static func removeDaily(in temporary: URL = FileManager.default.temporaryDirectory) {
        guard !QABackground.isOn else { return }
        Task.detached(priority: .background) {
            try? await Task.sleep(for: startPause)
            while !Task.isCancelled {
                if let data = try? WindowsDataFolder.url() { remove(in: temporary, unlessNamedIn: data) }
                for folder in await WindowsAgentToolService.shared.takeUnneededUploads() {
                    try? FileManager.default.removeItem(at: folder)
                }
                try? await Task.sleep(for: pause)
            }
        }
    }

    @discardableResult
    static func remove(in temporary: URL, unlessNamedIn data: URL, now: Date = Date()) -> [String] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: temporary.nativePath)) ?? [])
            .filter(MailAttachmentDownload.isFolderName)
        guard !names.isEmpty, let words = try? unsentWords(in: data) else { return [] }
        return names.filter { name in
            !words.contains(name.suffix(36).lowercased())
                && removeFolder(temporary.appending(path: name, directoryHint: .isDirectory), untouchedSince: now - age)
        }
    }

    private static func unsentWords(in data: URL) throws -> String {
        StateFileWriter.shared.flush()
        var words = ""
        for name in ["drafts/drafts.json", "drafts/mail.json", "schedules.json"] {
            let file = data.appending(path: name)
            for copy in StateFile.copiesAside(of: file) {
                words += try StateFile.data(copy).map { String(decoding: $0, as: UTF8.self) + "\n" } ?? ""
            }
            guard let saved = try StateFile.data(file) else { continue }
            _ = try JSONSerialization.jsonObject(with: saved, options: .fragmentsAllowed)
            words += String(decoding: saved, as: UTF8.self) + "\n"
        }
        let preferences = data.appending(path: WindowsPreferences.fileName).appendingPathExtension("plist")
        if let saved = try StateFile.data(preferences) {
            words += self.words(of: try PropertyListSerialization.propertyList(from: saved, format: nil))
        }
        return words.lowercased()
    }

    private static func words(of value: Any) -> String {
        switch value {
        case let text as String: text + "\n"
        case let data as Data: String(decoding: data, as: UTF8.self) + "\n"
        case let list as [Any]: list.map(words).joined()
        case let values as [String: Any]: values.values.map(words).joined()
        default: ""
        }
    }

    private static func removeFolder(_ folder: URL, untouchedSince limit: Date) -> Bool {
        guard let found = Found(folder), found.isFolder, !found.isLink, found.written < limit,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath), names.count <= 1 else {
            return false
        }
        if let name = names.first {
            let file = folder.appending(path: name, directoryHint: .notDirectory)
            guard let found = Found(file), !found.isFolder, !found.isLink, max(found.written, found.read) < limit,
                  file.nativePath.withCString(encodedAs: UTF16.self, { DeleteFileW($0) }) else { return false }
        }
        return FileLinks.removeEmptyFolder(at: folder.nativePath)
    }

    private struct Found {
        let isFolder: Bool
        let isLink: Bool
        let written: Date
        let read: Date

        init?(_ url: URL) {
            var data = WIN32_FILE_ATTRIBUTE_DATA()
            guard url.nativePath.withCString(encodedAs: UTF16.self, {
                GetFileAttributesExW($0, GetFileExInfoStandard, &data)
            }) else { return nil }
            isFolder = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            isLink = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
            written = max(Self.date(data.ftCreationTime), Self.date(data.ftLastWriteTime))
            read = Self.date(data.ftLastAccessTime)
        }

        private static func date(_ time: FILETIME) -> Date {
            let ticks = UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
            return Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600)
        }
    }
}
