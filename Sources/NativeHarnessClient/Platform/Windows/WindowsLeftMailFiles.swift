import Foundation
import WinSDK

enum WindowsLeftMailFiles {
    static let age: TimeInterval = 3 * 24 * 3600
    private static let startPause: Duration = .seconds(60)

    static func removeLater(in temporary: URL = FileManager.default.temporaryDirectory) {
        Task.detached(priority: .background) {
            try? await Task.sleep(for: startPause)
            remove(in: temporary)
        }
    }

    @discardableResult
    static func remove(in temporary: URL, now: Date = Date()) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.nativePath)) ?? []
        return names.filter { name in
            MailAttachmentDownload.isFolderName(name)
                && removeFolder(temporary.appending(path: name, directoryHint: .isDirectory), untouchedSince: now - age)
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
