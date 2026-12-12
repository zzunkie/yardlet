import Foundation

enum HarnessFollowUpPriority: String, Codable, Equatable, Sendable {
    case next
    case now
}

struct HarnessFollowUpDelivery: Codable, Equatable, Sendable {
    enum State: String, Codable, Equatable, Sendable {
        case read
        case dropped
        case returned
    }

    let messageID: String
    let state: State
    var joinsRunningTurn: Bool? = nil
}

enum HarnessFollowUpSendNow: String, Codable, Equatable, Sendable {
    case delivering
    case stopped
    case nothingWaiting = "nothing_waiting"
}

struct HarnessFollowUpNotNow: Error {}

protocol HarnessFollowUpQueueing: Actor {
    func sendFollowUp(
        _ input: HarnessUserInput,
        messageID: String,
        priority: HarnessFollowUpPriority,
        to session: HarnessSessionHandle
    ) async throws

    func cancelFollowUp(messageID: String, in session: HarnessSessionHandle) async throws -> Bool

    func canSendFollowUpNow(in session: HarnessSessionHandle) async -> Bool

    func sendFollowUpNow(messageID: String, in session: HarnessSessionHandle) async throws -> HarnessFollowUpSendNow?
}

extension HarnessUserInput.ImageAttachment {
    func composerInput(detail: CodexImageDetail? = nil) -> CodexUserInput {
        url.scheme == "data" ? .image(url, detail: detail) : .localImage(url, detail: detail)
    }
}

extension CodexComposerDraft {
    init(_ input: HarnessUserInput) {
        let text: [CodexUserInput] = input.text.isEmpty ? [] : [.text(input.text)]
        let images = input.images.map { $0.composerInput() }
        self.init(inputs: text + images + input.mentions.compactMap(CodexUserInput.localMention(for:))
            + input.media.compactMap(\.composerInput))
    }

    init(_ text: String) {
        self.init(inputs: text.isEmpty ? [] : [.text(text)])
    }
}
