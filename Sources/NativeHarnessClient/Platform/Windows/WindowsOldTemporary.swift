import Foundation
import WinSDK

enum WindowsOldTemporary {
    static func removeFolder(_ folder: URL, holding most: Int, untouchedSince limit: Date) -> Bool {
        guard let found = Found(folder), found.isFolder, !found.isLink, found.written < limit,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath), names.count <= most else {
            return false
        }
        let files = names.map { folder.appending(path: $0, directoryHint: .notDirectory) }
        guard files.allSatisfy({ isOldFile($0, limit) }), files.allSatisfy(delete) else { return false }
        return FileLinks.removeEmptyFolder(at: folder.nativePath)
    }

    static func removeFile(_ file: URL, untouchedSince limit: Date) -> Bool {
        isOldFile(file, limit) && delete(file)
    }

    private static func isOldFile(_ file: URL, _ limit: Date) -> Bool {
        guard let found = Found(file) else { return false }
        return !found.isFolder && !found.isLink && max(found.written, found.read) < limit
    }

    private static func delete(_ file: URL) -> Bool {
        file.nativePath.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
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
