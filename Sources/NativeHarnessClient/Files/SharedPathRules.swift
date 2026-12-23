import Foundation
import YardletRemote

typealias PathRules = YardletRemote.PathRules

extension URL {
    var nativePath: String { PathRules.current.nativePath(of: self) }

    var parentFolder: URL? {
        PathRules.current.parent(of: PathRules.current.path(of: self)).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }
}
