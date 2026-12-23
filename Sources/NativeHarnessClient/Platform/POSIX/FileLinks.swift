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

    static func make(at path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    static func remove(at path: String) -> Bool { unlink(path) == 0 }

    static func removeEmptyFolder(at path: String) -> Bool { rmdir(path) == 0 }
}
