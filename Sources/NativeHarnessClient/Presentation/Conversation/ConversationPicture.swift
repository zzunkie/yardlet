import Foundation

struct ConversationPicture: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case url(URL)
        case data(Data)
    }

    let key: String
    let name: String
    let source: Source?

    var inlineData: Data? {
        switch source {
        case let .data(data)?: data
        case let .url(url)? where url.scheme?.lowercased() == "data":
            InlineImageInput.image(from: url).flatMap { Data(base64Encoded: $0.base64Data) } ?? Self.drawing(in: url)
        case let .url(url)? where url.scheme == TranscriptMemoryImages.scheme: TranscriptMemoryImages.shared.data(for: url)
        default: nil
        }
    }

    var file: URL? {
        if case let .url(url)? = source, url.isFileURL { return url }
        return nil
    }

    private static func drawing(in url: URL) -> Data? {
        let text = url.absoluteString
        guard text.utf8.count <= 2 * InlineImageInput.maximumBytes, let comma = text.firstIndex(of: ",") else { return nil }
        let header = text[..<comma].lowercased().split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard header.first == "data:image/svg+xml",
              let words = String(text[text.index(after: comma)...]).removingPercentEncoding else { return nil }
        let data = header.last == "base64" ? Data(base64Encoded: words, options: .ignoreUnknownCharacters) : Data(words.utf8)
        return data.flatMap { ImageFileKind(head: $0) == .svg ? $0 : nil }
    }
}

extension ConversationTool {
    func pictures(in workspace: URL?) -> [ConversationPicture] {
        let own = images.map { image in
            let url = image.url.flatMap { !$0.isFileURL || TranscriptPictureTarget.isHere($0, workspace: workspace) ? $0 : nil }
            return ConversationPicture(key: image.url?.absoluteString ?? "", name: image.name ?? L10n.string("Image"),
                                       source: url.map { .url($0) })
        }
        return own + (mcpResult?.pictures ?? [])
    }
}

extension CodexMCPResultProjection {
    var pictures: [ConversationPicture] {
        blocks.compactMap { block in
            guard case let .image(id, data, _) = block else { return nil }
            return ConversationPicture(key: Self.previewKey(block: id, data: data),
                                       name: L10n.string("Tool result image"), source: .data(data))
        }
    }

    static func previewKey(block id: String, data: Data) -> String {
        "\(id):\(data.count)"
    }
}

extension ConversationItem {
    func toolPictures(in workspace: URL?) -> [ConversationPicture] {
        if case let .tool(tool) = kind { tool.pictures(in: workspace) } else { [] }
    }
}
