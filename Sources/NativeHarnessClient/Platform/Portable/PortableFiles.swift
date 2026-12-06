import Foundation

enum FileCloning {
    static func clone(_ source: URL, to destination: URL) -> Bool { false }
}

enum Trash {
    static func move(_ url: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}
