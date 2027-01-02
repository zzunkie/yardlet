import Foundation

enum HarnessSwitchContextMode: String, Codable, CaseIterable, Sendable {
    case full
    case short
    case none

    static let shortTokenBudget = 4_000

    func configuration(hasYardletTools: Bool) -> ContextBundleConfiguration? {
        switch self {
        case .full: ContextBundleConfiguration(hasYardletTools: hasYardletTools)
        case .short: ContextBundleConfiguration(tokenBudget: Self.shortTokenBudget, maxTokenBudget: Self.shortTokenBudget,
                                                hasYardletTools: hasYardletTools)
        case .none: nil
        }
    }
}

struct HarnessSwitchCarry: Codable, Hashable, Sendable {
    var mode: HarnessSwitchContextMode
    let origin: HarnessKind
    let target: HarnessKind
    let isReturn: Bool
    let returningAfter: TaskArchiveBoundary?
    let changedFiles: [String]
    let imagePaths: [String]
    var userMessages = 0
    var omittedUserMessages = 0
    var omittedAgentReplies = 0
    var changedFileCount = 0

    var omittedMessages: Int { omittedUserMessages + omittedAgentReplies }

    var readsOriginAppTurns: Bool { NativeAppTurnReading.readsNativeAppTurns(origin) }

    func targetTakesImages(negotiated: Bool?) -> Bool {
        HarnessComposerInputPolicy(harness: target, negotiatedImageInput: negotiated).carriesImages
    }

    func reattachedImages(negotiated: Bool?) -> [String] {
        mode == .none || !targetTakesImages(negotiated: negotiated) ? [] : imagePaths
    }

    func sendsImagesAsPaths(negotiated: Bool?) -> Bool {
        mode != .none && !imagePaths.isEmpty && !targetTakesImages(negotiated: negotiated)
    }
}

extension HarnessSwitchContext {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp"]

    static func carried(
        archive: [ConversationArchiveItem], returningAfter boundary: TaskArchiveBoundary?, changedFiles: [String],
        from origin: HarnessKind, to target: HarnessKind, mode: HarnessSwitchContextMode, hasYardletTools: Bool = false,
        isImage: (String) -> Bool = HarnessSwitchContext.isReadableImageFile
    ) -> (text: String, carry: HarnessSwitchCarry) {
        var carry = HarnessSwitchCarry(mode: mode, origin: origin, target: target, isReturn: boundary != nil,
                                       returningAfter: boundary, changedFiles: changedFiles,
                                       imagePaths: lastMessageImages(in: archive, after: boundary, isFile: isImage))
        guard let configuration = mode.configuration(hasYardletTools: hasYardletTools) else { return ("", carry) }
        let bundle = bundle(archive: archive, nativeTurns: [], returningAfter: boundary, changedFiles: changedFiles,
                            configuration: configuration)
        carry.userMessages = bundle.manifest.includedUserMessages
        carry.omittedUserMessages = bundle.manifest.omittedUserMessages
        carry.omittedAgentReplies = bundle.manifest.omittedAgentReplies
        carry.changedFileCount = bundle.manifest.includedChangedFiles
        let envelope = envelope(bundle, isReturn: boundary != nil, from: origin)
        return (envelope.isEmpty ? "" : envelope.text, carry)
    }

    static func lastMessageImages(in archive: [ConversationArchiveItem], after boundary: TaskArchiveBoundary? = nil,
                                  isFile: (String) -> Bool = isReadableImageFile) -> [String] {
        guard let last = ContextBundleBuilder.activeArchiveItems(from: archive).last(where: {
            $0.kind == .userMessage && $0.payload.metadata?["origin"] == nil
        }), boundary.map({ last.sequence > $0.sequence }) ?? true else { return [] }
        return (last.payload.attachments ?? []).compactMap { attachment in
            guard let location = attachment.location, location.hasPrefix("/") else { return nil }
            let isImage = attachment.mimeType?.hasPrefix("image/") == true
                || imageExtensions.contains(URL(filePath: location).pathExtension.lowercased())
            return isImage && isFile(location) ? location : nil
        }
    }

    static func isReadableImageFile(_ path: String) -> Bool {
        let url = URL(filePath: path)
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isReadableFile(atPath: path)
    }
}

extension TaskSessionChain {
    mutating func noteHandoff(_ text: String, carry: HarnessSwitchCarry) {
        guard let pending, pending.phase == .prepared else { return }
        self.pending?.context = text
        self.pending?.carry = carry
        guard let index = entries.firstIndex(where: { $0.id == pending.targetEntryID }),
              let last = entries[index].ranges.indices.last else { return }
        entries[index].ranges[last].handoff = text
    }
}
