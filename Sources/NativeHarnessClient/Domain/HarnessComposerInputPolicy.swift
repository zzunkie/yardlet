import Foundation

enum HarnessImageInputSupport: Equatable, Sendable {
    case always
    case negotiated
    case unavailable
}

struct HarnessComposerInputPolicy: Equatable, Sendable {
    let harness: HarnessKind
    let imageSupport: HarnessImageInputSupport
    let negotiatedImageInput: Bool?
    let negotiatedAudioInput: Bool?
    let uploadsFiles: Bool

    init(harness: HarnessKind, negotiatedImageInput: Bool? = nil, negotiatedAudioInput: Bool? = nil, uploadsFiles: Bool = false) {
        self.harness = harness
        self.uploadsFiles = uploadsFiles
        self.negotiatedImageInput = negotiatedImageInput
        self.negotiatedAudioInput = negotiatedAudioInput
        if harness == .codex {
            imageSupport = .always
            return
        }
        switch HarnessCatalog.descriptor(for: harness)?.transport {
        case .claudeStreamJSON, .piRPC, .msp:
            imageSupport = .always
        case .acp:
            imageSupport = .negotiated
        case .cursorStreamJSON, .codexAppServer, nil:
            imageSupport = .unavailable
        }
    }

    var carriesImages: Bool {
        switch imageSupport {
        case .always: true
        case .unavailable: false
        case .negotiated: negotiatedImageInput ?? true
        }
    }

    var showsAttachmentControl: Bool { carriesImages }

    var showsMentionControl: Bool { imageSupport != .unavailable || uploadsFiles }

    var takesPastedImages: Bool { carriesImages || uploadsFiles }

    var acceptsAudioAttachments: Bool {
        harness == .codex || (imageSupport == .negotiated && negotiatedAudioInput == true)
    }

    var attachmentRefusalNotice: String {
        L10n.format(
            "%@ cannot send this attachment. Remove it to send the message.",
            harness.displayName
        )
    }

    func imageRefusal(for draft: CodexComposerDraft) -> String? {
        guard !carriesImages, !HarnessUserInput.projecting(draft).input.images.isEmpty else { return nil }
        return attachmentRefusalNotice
    }

    func submission(for draft: CodexComposerDraft) -> HarnessComposerSubmission {
        let projection = HarnessUserInput.projecting(draft)
        let losesImages = !projection.input.images.isEmpty && !carriesImages
        let losesAudio = !projection.input.media.isEmpty && !acceptsAudioAttachments
        guard projection.carriesEverything, !losesImages, !losesAudio else {
            return .refuse(attachmentRefusalNotice)
        }
        return .send(projection.input)
    }
}

enum HarnessComposerSubmission: Equatable, Sendable {
    case send(HarnessUserInput)
    case refuse(String)
}
