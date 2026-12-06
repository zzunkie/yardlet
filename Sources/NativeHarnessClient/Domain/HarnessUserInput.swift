import Foundation

struct HarnessUserInput: Equatable, Sendable {
    struct ImageAttachment: Equatable, Sendable {
        let url: URL
        let mimeType: String

        init(url: URL, mimeType: String) {
            self.url = url.standardizedFileURL
            self.mimeType = mimeType
        }

        init?(url: URL) {
            guard let mimeType = HarnessUserInput.imageMIMEType(for: url) else { return nil }
            self.init(url: url, mimeType: mimeType)
        }
    }

    struct EncodedImage: Equatable, Sendable {
        let mimeType: String
        let base64Data: String
    }

    var text: String
    var images: [ImageAttachment]
    var mentions: [URL]

    init(text: String, images: [ImageAttachment] = [], mentions: [URL] = []) {
        self.text = text
        self.images = images
        self.mentions = mentions.map(\.standardizedFileURL)
    }

    var hasAttachments: Bool { !images.isEmpty || !mentions.isEmpty }

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasAttachments
    }

    var promptText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mentions.isEmpty else { return trimmed }
        let lines = mentions.map { "@\($0.path(percentEncoded: false))" }
        return ([trimmed].filter { !$0.isEmpty } + lines).joined(separator: "\n")
    }

    var transcriptImages: [TranscriptImageAttachment] {
        images.map { TranscriptImageAttachment(url: $0.url) }
    }

    func encodedImages() throws -> [EncodedImage] {
        try images.map { attachment in
            if attachment.url.scheme == "data" {
                guard let image = InlineImageInput.image(from: attachment.url), image.mimeType == attachment.mimeType else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("The saved image attachment is unavailable."))
                }
                return image
            }
            guard let data = try? Data(contentsOf: attachment.url) else {
                throw HarnessAdapterError.attachmentUnreadable(attachment.url)
            }
            return EncodedImage(
                mimeType: attachment.mimeType,
                base64Data: data.base64EncodedString()
            )
        }
    }

    static func imageMIMEType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic": "image/heic"
        case "heif": "image/heif"
        case "tif", "tiff": "image/tiff"
        default: nil
        }
    }
}

extension HarnessUserInput {
    struct Projection: Equatable, Sendable {
        var input: HarnessUserInput
        var unsupported: [CodexUserInput]

        var carriesEverything: Bool { unsupported.isEmpty }
    }

    static func projecting(_ draft: CodexComposerDraft) -> Projection {
        var text: [String] = []
        var images: [ImageAttachment] = []
        var mentions: [URL] = []
        var unsupported: [CodexUserInput] = []
        for input in draft.inputs {
            switch input {
            case let .text(value, _):
                text.append(value)
            case let .localImage(url, _):
                if let attachment = ImageAttachment(url: url) {
                    images.append(attachment)
                } else {
                    unsupported.append(input)
                }
            case let .mention(_, path):
                mentions.append(path)
            case let .image(url, _):
                if let image = InlineImageInput.image(from: url) {
                    images.append(.init(url: url, mimeType: image.mimeType))
                } else { unsupported.append(input) }
            case .audio, .localAudio, .skill, .unknown:
                unsupported.append(input)
            }
        }
        return Projection(
            input: HarnessUserInput(
                text: text.joined(separator: "\n"),
                images: images,
                mentions: mentions
            ),
            unsupported: unsupported
        )
    }
}
