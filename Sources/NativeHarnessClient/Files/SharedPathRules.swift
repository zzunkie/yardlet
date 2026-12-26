import Foundation
import YardletRemote

typealias PathRules = YardletRemote.PathRules

extension URL {
    var nativePath: String { PathRules.current.nativePath(of: self) }

    var programPath: String {
        PathRules.current.isWindows && isFileURL ? nativePath : path(percentEncoded: false)
    }

    var parentFolder: URL? {
        PathRules.current.parent(of: PathRules.current.path(of: self)).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }
}

#if os(Windows)
extension URL {
    @_disfavoredOverload
    var standardizedFileURL: URL { PathRules.windows.standardized(self) }

    @_disfavoredOverload
    func resolvingSymlinksInPath() -> URL { PathRules.windows.resolvingLinks(self) }
}
#endif
