import Foundation
import WinSDK
import YardletRemote

enum MissingTaskDirectory {
    private static let rules = PathRules.windows

    static func canCreate(_ folder: URL) -> Bool {
        guard let path = path(for: folder) else { return false }
        return path.withCString(encodedAs: UTF16.self) {
            GetFileAttributesW($0) == INVALID_FILE_ATTRIBUTES && GetLastError() == DWORD(ERROR_FILE_NOT_FOUND)
        }
    }

    static func create(_ folder: URL) throws {
        guard let path = path(for: folder) else { throw CocoaError(.fileWriteNoPermission) }
        let error = path.withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, nil) ? 0 : GetLastError() }
        guard error == 0 else {
            throw CocoaError(error == DWORD(ERROR_ALREADY_EXISTS) ? .fileWriteFileExists : .fileWriteNoPermission)
        }
    }

    static func isOnUnmountedVolume(_ folder: URL) -> Bool {
        guard let root = root(of: folder.nativePath) else { return false }
        return attributes(root) == nil
    }

    private static func root(of path: String) -> String? {
        let parts = names(path)
        if rules.isNetworkOrDevice(path) { return parts.count < 2 ? nil : "\\\\\(parts[0])\\\(parts[1])\\" }
        return rules.isAbsolute(path) ? parts.first.map { String($0.prefix(2)) + "\\" } : nil
    }

    private static func names(_ path: String) -> [String] { rules.names(path).filter { !$0.isEmpty } }

    private static func path(for folder: URL) -> String? {
        let path = folder.nativePath
        guard folder.isFileURL, rules.isAbsolute(path), !rules.isNetworkOrDevice(path),
              let name = names(path).last, !name.contains(":"), !PathRules.isReadAsAnotherNameOnWindows(name),
              let above = rules.parent(of: path).flatMap(CanonicalPath.resolve).map(rules.nativePath),
              rules.isAbsolute(above), !rules.isNetworkOrDevice(above),
              attributes(above).map({ $0 & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 }) == true, permitsCreation(in: above) else {
            return nil
        }
        return (above.hasSuffix("\\") ? above : above + "\\") + name
    }

    private static func permitsCreation(in parent: String) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let system = ["SystemRoot", "ProgramFiles", "ProgramFiles(x86)", "ProgramData"].compactMap { environment[$0] }
        guard !system.contains(where: { rules.isInside(parent, folder: $0) }) else { return false }
        return environment["PUBLIC"].flatMap(rules.parent).map { rules.key(parent) != rules.key($0) } ?? true
    }

    private static func attributes(_ path: String) -> DWORD? {
        let found = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        return found == INVALID_FILE_ATTRIBUTES ? nil : found
    }
}
