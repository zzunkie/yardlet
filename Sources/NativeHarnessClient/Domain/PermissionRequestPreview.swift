import Foundation

enum PermissionRequestPreview: Codable, Equatable, Sendable {
    case edits(path: String, edits: [PermissionEditPreview], omittedEditCount: Int)
    case write(path: String, content: PermissionPreviewText)
    case command(PermissionPreviewText, description: String?)

    static let editLimit = 20

    func repeats(_ detail: String) -> Bool {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case let .command(_, description):
            return trimmed == description
        case let .edits(path, _, _), let .write(path, _):
            return !trimmed.isEmpty && (trimmed == path || path.hasSuffix("/" + trimmed))
        }
    }
}

struct PermissionEditPreview: Codable, Equatable, Sendable {
    let oldText: PermissionPreviewText
    let newText: PermissionPreviewText
    let replacesAll: Bool
}

struct PermissionPreviewText: Codable, Equatable, Sendable {
    static let lineLimit = 200
    static let characterLimit = 20_000

    let text: String
    let omittedLineCount: Int

    init(text: String, omittedLineCount: Int) {
        self.text = text
        self.omittedLineCount = omittedLineCount
    }

    init(bounding source: String, lineLimit: Int = Self.lineLimit, characterLimit: Int = Self.characterLimit) {
        let window = TranscriptCodeWindow(source, lineLimit: lineLimit, characterLimit: characterLimit)
        let cutMidLine = source.dropFirst(window.text.count).first?.isNewline == false
        let kept = Self.lineCount(window.text) - (cutMidLine ? 1 : 0)
        let omitted = window.isTruncated ? Self.lineCount(source) - kept : 0
        text = omitted > 0 ? window.text : source
        omittedLineCount = max(0, omitted)
    }

    static func lineCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let breaks = text.utf8.reduce(0) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        return text.utf8.last == UInt8(ascii: "\n") ? breaks : breaks + 1
    }
}
