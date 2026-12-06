import Foundation

enum CanonicalPath {
    static func resolve(_ path: String) -> String? {
        #if os(Windows)
        let url = URL(filePath: path).standardizedFileURL.resolvingSymlinksInPath()
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url.path(percentEncoded: false) : nil
        #else
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
        #endif
    }
}
