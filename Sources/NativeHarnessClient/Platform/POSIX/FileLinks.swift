import Foundation

enum FileLinks {
    static var linksFiles: Bool { true }

    static func destination(at path: String) -> String? {
        let fileManager = FileManager.default
        guard (try? fileManager.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeSymbolicLink else {
            return nil
        }
        return (try? fileManager.destinationOfSymbolicLink(atPath: path)) ?? ""
    }

    static func identity(at path: String) -> FileIdentity {
        var value = stat()
        guard lstat(path, &value) == 0 else { return [ENOENT, ENOTDIR].contains(errno) ? .missing : .unknown }
        return .file(volume: UInt64(truncatingIfNeeded: value.st_dev), number: UInt64(value.st_ino))
    }

    static func make(at path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    static func remove(at path: String) -> Bool { unlink(path) == 0 }

    static func removeEmptyFolder(at path: String) -> Bool { rmdir(path) == 0 }
}
