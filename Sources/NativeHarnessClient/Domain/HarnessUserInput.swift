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

    struct MediaAttachment: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case audio
            case video
            case pdf
        }

        let url: URL
        let mimeType: String

        var kind: Kind {
            if mimeType == "application/pdf" { return .pdf }
            return mimeType.hasPrefix("audio/") ? .audio : .video
        }

        init?(url: URL) {
            guard let mimeType = HarnessUserInput.mediaMIMEType(for: url) else { return nil }
            self.url = url.standardizedFileURL
            self.mimeType = mimeType
        }

        var composerInput: CodexUserInput? {
            kind == .audio ? .localAudio(url) : CodexUserInput.localMention(for: url)
        }
    }

    var text: String
    var images: [ImageAttachment]
    var media: [MediaAttachment]
    var mentions: [URL]
    var clientMessageID: String?

    init(text: String, images: [ImageAttachment] = [], media: [MediaAttachment] = [], mentions: [URL] = []) {
        self.text = text
        self.images = images
        self.media = media
        self.mentions = mentions.map(\.standardizedFileURL)
    }

    var hasAttachments: Bool { !images.isEmpty || !media.isEmpty || !mentions.isEmpty }

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasAttachments
    }

    var promptText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = mentions + media.map(\.url)
        guard !files.isEmpty else { return trimmed }
        let lines = files.map { "@\($0.programPath)" }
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
            let name = attachment.url.lastPathComponent
            guard let size = AttachmentFile(attachment.url)?.size else {
                throw HarnessAdapterError.attachmentUnreadable(attachment.url)
            }
            guard size > 0 else { throw AttachmentRefusal.empty(name) }
            guard size <= AttachmentCheck.largestImage else {
                throw AttachmentRefusal.tooLarge(name, megabytes: AttachmentCheck.largestImage / 1_048_576)
            }
            guard let data = try? Data(contentsOf: attachment.url) else {
                throw HarnessAdapterError.attachmentUnreadable(attachment.url)
            }
            let kind = ImageFileKind(head: data)
            guard kind == nil || kind?.sentType != nil else { throw AttachmentRefusal.unsupported(name) }
            return EncodedImage(
                mimeType: kind?.sentType ?? attachment.mimeType,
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
        case "bmp": "image/bmp"
        default: nil
        }
    }

    static func mediaMIMEType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "wav": "audio/wav"
        case "mp3": "audio/mpeg"
        case "m4a": "audio/mp4"
        case "aac": "audio/aac"
        case "flac": "audio/flac"
        case "ogg": "audio/ogg"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "webm": "video/webm"
        case "pdf": "application/pdf"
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
        var media: [MediaAttachment] = []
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
            case let .localAudio(url):
                if let attachment = MediaAttachment(url: url), attachment.kind == .audio {
                    media.append(attachment)
                } else {
                    unsupported.append(input)
                }
            case .audio, .skill, .unknown:
                unsupported.append(input)
            }
        }
        return Projection(
            input: HarnessUserInput(
                text: text.joined(separator: "\n"),
                images: images,
                media: media,
                mentions: mentions
            ),
            unsupported: unsupported
        )
    }
}
