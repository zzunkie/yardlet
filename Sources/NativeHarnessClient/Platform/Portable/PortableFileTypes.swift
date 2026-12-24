import Foundation

enum FileTypes {
    private static let mimeTypes: [String: String] = [
        "pdf": "application/pdf", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "gif": "image/gif", "webp": "image/webp", "heic": "image/heic", "tif": "image/tiff",
        "tiff": "image/tiff", "bmp": "image/bmp", "svg": "image/svg+xml", "ico": "image/x-icon",
        "txt": "text/plain", "md": "text/markdown", "csv": "text/csv", "html": "text/html",
        "htm": "text/html", "css": "text/css", "js": "text/javascript", "json": "application/json",
        "xml": "application/xml", "zip": "application/zip", "gz": "application/gzip",
        "doc": "application/msword", "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls": "application/vnd.ms-excel", "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt": "application/vnd.ms-powerpoint",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "mp3": "audio/mpeg", "wav": "audio/wav", "m4a": "audio/mp4", "aac": "audio/aac", "flac": "audio/flac",
        "ogg": "audio/ogg", "mp4": "video/mp4", "mov": "video/quicktime", "m4v": "video/x-m4v", "webm": "video/webm",
        "avi": "video/x-msvideo", "mkv": "video/x-matroska", "avif": "image/avif", "heif": "image/heif"
    ]

    static func mimeType(forExtension pathExtension: String) -> String? {
        mimeTypes[pathExtension.lowercased()]
    }

    static func extensions(ofMimeType type: String) -> [String] {
        let type = type.lowercased(), family = type.hasSuffix("/*") ? String(type.dropLast()) : nil
        return mimeTypes.filter { family.map($0.value.hasPrefix) ?? ($0.value == type) }.keys.sorted()
    }

    static func mediaKind(forExtension pathExtension: String) -> WorkspaceFileMedia.Kind? {
        guard let type = mimeType(forExtension: pathExtension) else { return nil }
        switch type.prefix(while: { $0 != "/" }) {
        case "image": return .image
        case "audio": return .audio
        case "video": return .movie
        default: return type == "application/pdf" ? .pdf : nil
        }
    }
}
