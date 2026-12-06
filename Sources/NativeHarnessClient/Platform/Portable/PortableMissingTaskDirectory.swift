import Foundation

enum MissingTaskDirectory {
    static func isOnUnmountedVolume(_ folder: URL) -> Bool { false }
    static func canCreate(_ folder: URL) -> Bool { false }
    static func create(_ folder: URL) throws { throw CocoaError(.featureUnsupported) }
}
