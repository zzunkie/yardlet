import Foundation

enum ImageFileKind: String, CaseIterable, Sendable {
    case png, jpeg = "jpg", gif, webP = "webp", bmp, tiff, heic, svg

    static let drawingHeadLength = 65_536

    init?(head: Data) {
        let bytes = [UInt8](head.prefix(1_024))
        func has(_ text: String, at: Int = 0) -> Bool { bytes.dropFirst(at).starts(with: Array(text.utf8)) }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            self = .png
        } else if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            self = .jpeg
        } else if has("GIF8") {
            self = .gif
        } else if has("RIFF"), has("WEBP", at: 8) {
            self = .webP
        } else if has("BM") {
            self = .bmp
        } else if bytes.starts(with: [0x49, 0x49, 0x2A, 0]) || bytes.starts(with: [0x4D, 0x4D, 0, 0x2A]) {
            self = .tiff
        } else if has("ftyphei", at: 4) || has("ftyphev", at: 4) || has("ftypmif1", at: 4) {
            self = .heic
        } else if head.prefix(Self.drawingHeadLength).range(of: Data("<svg".utf8)) != nil {
            self = .svg
        } else {
            return nil
        }
    }

    private var fileExtensions: Set<String> {
        switch self {
        case .jpeg: ["jpg", "jpeg", "jpe", "jfif"]
        case .tiff: ["tiff", "tif"]
        case .heic: ["heic", "heif"]
        default: [rawValue]
        }
    }

    static func fileName(for name: String, data: Data) -> String {
        let kind = Self(head: data) ?? .png
        let clean = name.map { "\\/:*?\"<>|".contains($0) || $0.isNewline ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces)
        let current = (clean as NSString).pathExtension.lowercased()
        if kind.fileExtensions.contains(current) { return clean }
        return "\(clean.isEmpty ? L10n.string("Image") : clean).\(kind.rawValue)"
    }
}
