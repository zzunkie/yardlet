import Foundation

enum FileLinks {
    static var linksFiles: Bool { false }

    static func destination(at path: String) -> String? { nil }

    static func identity(at path: String) -> FileIdentity { .unknown }

    static func make(at path: String, to destination: String) throws {
        throw CocoaError(.featureUnsupported)
    }

    static func remove(at path: String) -> Bool { false }

    static func removeEmptyFolder(at path: String) -> Bool { false }
}
