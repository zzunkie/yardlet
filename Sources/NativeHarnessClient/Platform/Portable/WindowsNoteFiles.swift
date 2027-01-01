#if os(Windows)
import Foundation
import WinSDK
import YardletRemote

enum WindowsNoteFiles {
    struct Entry: Equatable, Sendable {
        let name: String
        let type: FileAttributeType
        let modified: Date
        let size: UInt64
        let isInCloud: Bool
    }

    private static let inCloud = DWORD(0x0044_1000)

    static func type(of url: URL) -> FileAttributeType? {
        let path = WindowsFileOpening.extended(url.nativePath)
        let attributes = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard attributes != INVALID_FILE_ATTRIBUTES else { return nil }
        guard attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 else { return type(attributes, tag: 0) }
        return entry(at: url)?.type
    }

    static func entry(at url: URL) -> Entry? {
        guard WindowsScopedFolder.isPlainName(url.lastPathComponent) else { return nil }
        return entries(matching: url.nativePath)?.first
    }

    static func entries(in folder: URL) -> [Entry]? {
        entries(matching: WindowsScopedFolder.child(folder.nativePath, "*"))
    }

    static func move(_ file: URL, to target: URL) throws {
        let places = [file, target].map { Array(WindowsFileOpening.extended($0.nativePath).utf16) + [0] }
        guard MoveFileExW(places[0], places[1], 0) else {
            throw WindowsFileOpening.failure(GetLastError(), .fileWriteUnknown, at: file.nativePath)
        }
    }

    private static func entries(matching pattern: String) -> [Entry]? {
        var found = WIN32_FIND_DATAW()
        let search = WindowsFileOpening.extended(pattern).withCString(encodedAs: UTF16.self) {
            FindFirstFileExW($0, FindExInfoBasic, &found, FindExSearchNameMatch, nil, 0)
        }
        guard let search, search != INVALID_HANDLE_VALUE else { return nil }
        defer { FindClose(search) }
        var entries: [Entry] = []
        repeat {
            let name = withUnsafeBytes(of: found.cFileName) {
                String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self)
            }
            guard name != ".", name != ".." else { continue }
            entries.append(Entry(name: name, type: type(found.dwFileAttributes, tag: found.dwReserved0),
                                 modified: date(found.ftLastWriteTime),
                                 size: UInt64(found.nFileSizeHigh) << 32 | UInt64(found.nFileSizeLow),
                                 isInCloud: found.dwFileAttributes & inCloud != 0))
        } while FindNextFileW(search, &found)
        return entries
    }

    static func type(_ attributes: DWORD, tag: DWORD) -> FileAttributeType {
        if WindowsScopedFolder.isLink(attributes, tag: tag) { return .typeSymbolicLink }
        return attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 ? .typeDirectory : .typeRegular
    }

    private static func date(_ time: FILETIME) -> Date {
        let ticks = UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
        return Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600)
    }
}
#endif
