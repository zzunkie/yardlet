import Foundation

extension JSONValue {
    var readableText: String? {
        switch self {
        case .null:
            return nil
        case let .string(value):
            return value.isEmpty ? nil : value
        case let .object(object) where object.isEmpty:
            return nil
        case let .array(values) where values.isEmpty:
            return nil
        default:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(self) else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            return text.isEmpty ? nil : text
        }
    }

    var contentText: String? {
        if case let .string(value) = self { return value.isEmpty ? nil : value }
        guard case let .array(values) = self else { return nil }
        let chunks = values.compactMap { block -> String? in
            if case let .string(value) = block { return value }
            guard block["type"]?.stringValue == "text" else { return nil }
            return block["text"]?.stringValue
        }
        let text = chunks.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    var contentImages: [TranscriptImageAttachment]? {
        guard case let .array(values) = self else { return nil }
        var images: [TranscriptImageAttachment] = []
        for block in values where images.count < 8 && block["type"]?.stringValue == "image" {
            let source = block["source"]
            let mimeType = source?["media_type"]?.stringValue ?? block["mimeType"]?.stringValue
            let data = source?["type"]?.stringValue == "base64" ? source?["data"]?.stringValue : block["data"]?.stringValue
            guard let mimeType, let data, let url = InlineImageInput.url(mimeType: mimeType, base64: data) else { continue }
            images.append(TranscriptImageAttachment(url: url, name: nil))
        }
        return images.isEmpty ? nil : images
    }
}
