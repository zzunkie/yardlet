import Foundation

enum Trash {
    static func move(_ url: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}
