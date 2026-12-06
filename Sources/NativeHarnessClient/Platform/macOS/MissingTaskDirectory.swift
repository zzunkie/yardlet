import Darwin
import Foundation

/// Creates just the missing leaf, relative to an already-open parent. A link, file, missing
/// volume or directory swapped in after the banner was drawn cannot become a creation target.
enum MissingTaskDirectory {
    static func canCreate(_ folder: URL) -> Bool {
        (try? withParent(of: folder) { parent, name in
            var entry = stat()
            return fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == -1 && errno == ENOENT
                && faccessat(parent, ".", W_OK | X_OK, 0) == 0
        }) == true
    }

    static func create(_ folder: URL) throws {
        try withParent(of: folder) { parent, name in
            guard mkdirat(parent, name, 0o755) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    private static func withParent<T>(of folder: URL, _ body: (Int32, String) throws -> T) throws -> T {
        let name = folder.lastPathComponent
        let host = folder.host(percentEncoded: false) ?? ""
        guard folder.isFileURL, host.isEmpty || host.lowercased() == "localhost",
              !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !folder.nativePath.contains("\0"),
              let parent = CanonicalPath.resolve(folder.deletingLastPathComponent().nativePath),
              permitsCreation(in: parent) else { throw CocoaError(.fileWriteNoPermission) }
        let components = parent.split(separator: "/").map(String.init)
        let descriptor = ScopedFiles(root: URL(filePath: "/")).open(components, directory: true)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(descriptor) }
        return try body(descriptor, name)
    }

    private static func permitsCreation(in parent: String) -> Bool {
        let names = parent.lowercased().split(separator: "/")
        guard let first = names.first else { return false }
        if first == "volumes" {
            // An unmounted disk can leave its mount-point folder behind on the system volume.
            guard names.count >= 2,
                  let volume = try? URL(filePath: parent).resourceValues(forKeys: [.volumeURLKey]).volume,
                  let path = CanonicalPath.resolve(volume.nativePath) else { return false }
            return path.lowercased().hasPrefix("/volumes/") && PathRules.current.isInside(parent, folder: path)
        }
        if first == "private" {
            if parent == "/private/tmp" || parent.hasPrefix("/private/tmp/") { return true }
            guard let temporary = CanonicalPath.resolve(FileManager.default.temporaryDirectory.nativePath) else { return false }
            return PathRules.current.isInside(parent, folder: temporary)
        }
        let system: Set<Substring> = ["applications", "bin", "cores", "dev", "etc", "library", "network",
                                      "sbin", "system", "usr", "var"]
        return !system.contains(first) && !(first == "users" && names.count == 1)
    }
}
