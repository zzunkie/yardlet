import Foundation
import YardletRemote

typealias PathRules = YardletRemote.PathRules

extension URL {
    var nativePath: String { PathRules.current.nativePath(of: self) }
}
