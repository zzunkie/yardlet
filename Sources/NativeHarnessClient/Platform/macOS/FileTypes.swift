import Foundation
import UniformTypeIdentifiers

enum FileTypes {
    static func mimeType(forExtension pathExtension: String) -> String? {
        UTType(filenameExtension: pathExtension)?.preferredMIMEType
    }

    static func mediaKind(forExtension pathExtension: String) -> WorkspaceFileMedia.Kind? {
        guard let type = UTType(filenameExtension: pathExtension) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .movie) { return .movie }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .image) { return .image }
        return nil
    }
}
