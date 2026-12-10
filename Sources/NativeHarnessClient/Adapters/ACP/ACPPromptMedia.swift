import Foundation

struct ACPPromptMediaSupport: Equatable, Sendable {
    var audio: Bool
    var embeddedMedia: Bool

    static let none = ACPPromptMediaSupport(audio: false, embeddedMedia: false)

    init(audio: Bool, embeddedMedia: Bool) {
        self.audio = audio
        self.embeddedMedia = embeddedMedia
    }

    init(promptCapabilities: JSONValue?) {
        let audio = promptCapabilities?["audio"]?.boolValue == true
        self.audio = audio
        embeddedMedia = audio && promptCapabilities?["embeddedContext"]?.boolValue == true
    }

    func carries(_ kind: HarnessUserInput.MediaAttachment.Kind) -> Bool {
        switch kind {
        case .audio: audio
        case .video, .pdf: embeddedMedia
        }
    }
}

struct ACPEncodedMedia: Equatable, Sendable {
    let url: URL
    let mimeType: String
    let base64Data: String

    var block: JSONValue {
        if mimeType.hasPrefix("audio/") {
            return .object([
                "type": .string("audio"),
                "mimeType": .string(mimeType),
                "data": .string(base64Data)
            ])
        }
        return .object([
            "type": .string("resource"),
            "resource": .object([
                "uri": .string(url.absoluteString),
                "mimeType": .string(mimeType),
                "blob": .string(base64Data)
            ])
        ])
    }
}

struct ACPPromptContent: Equatable, Sendable {
    var text: String
    var media: [ACPEncodedMedia]

    static let maximumMediaBytes = 20_000_000
    static let maximumTotalMediaBytes = 50_000_000

    static func mayCarryMedia(_ input: HarnessUserInput, support: ACPPromptMediaSupport) -> Bool {
        (input.media + input.mentions.compactMap(HarnessUserInput.MediaAttachment.init(url:)))
            .contains { support.carries($0.kind) }
    }

    static func prepare(
        _ input: HarnessUserInput,
        support: ACPPromptMediaSupport,
        read: (URL, Int) -> Data? = ACPPromptContent.readRegularFile(_:maximumBytes:)
    ) -> ACPPromptContent {
        let candidates = input.mentions.map { (url: $0, attachment: HarnessUserInput.MediaAttachment(url: $0)) }
            + input.media.map { (url: $0.url, attachment: Optional($0)) }
        var media: [ACPEncodedMedia] = []
        var mentions: [URL] = []
        var budget = maximumTotalMediaBytes
        for candidate in candidates {
            guard budget > 0, let attachment = candidate.attachment, support.carries(attachment.kind),
                  let data = read(attachment.url, min(maximumMediaBytes, budget)) else {
                mentions.append(candidate.url)
                continue
            }
            budget -= data.count
            media.append(ACPEncodedMedia(
                url: attachment.url,
                mimeType: attachment.mimeType,
                base64Data: data.base64EncodedString()
            ))
        }
        let text = HarnessUserInput(text: input.text, mentions: mentions).promptText
        return ACPPromptContent(text: text, media: media)
    }

    static func readRegularFile(_ url: URL, maximumBytes: Int) -> Data? {
        guard url.isFileURL, !url.lastPathComponent.isEmpty,
              let file = ScopedFiles(root: url.deletingLastPathComponent()).openRegularFile([url.lastPathComponent]),
              file.size > 0, file.size <= Int64(maximumBytes),
              let data = try? file.read(Int(file.size), at: 0), data.count == Int(file.size) else { return nil }
        return data
    }
}
