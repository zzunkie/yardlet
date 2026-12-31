import Foundation
import Observation

@MainActor
protocol ComposerDraftEditing: AnyObject, Observable {
    var text: String { get set }
    var attachments: [CodexUserInput] { get set }
    var hostMentions: [WorkspaceFileMatch] { get set }
    var notice: String? { get set }
    var attachmentNotice: String? { get set }
    var attaching: WorkUnderWay { get }
    var selection: Range<String.Index>? { get }
    func rememberSelection(_ range: NSRange, in value: String)

    var isBashMode: Bool { get }
    @discardableResult func enterBashModeIfTyped(after previousText: String) -> Bool
    @discardableResult func leaveBashMode() -> Bool
}

struct ComposerMentionEdit: Equatable, Sendable {
    var caret: Int?
}

extension ComposerDraftEditing {
    var isBashMode: Bool { false }
    @discardableResult func enterBashModeIfTyped(after previousText: String) -> Bool { false }
    @discardableResult func leaveBashMode() -> Bool { false }

    func insertCommand(_ command: ProviderComposerCommand) {
        text = ComposerCommands.inserting(command, in: text)
        rememberSelection(NSRange(location: text.utf16.count, length: 0), in: text)
    }

    func refuseAttachment(_ words: String) {
        notice = words
        attachmentNotice = words
    }

    func dropAttachmentNotice() {
        if let attachmentNotice, notice == attachmentNotice { notice = nil }
        attachmentNotice = nil
    }

    func removeAttachment(at index: Int) {
        guard attachments.indices.contains(index) else { return }
        attachments.remove(at: index)
        dropAttachmentNotice()
    }

    func add(chosen inputs: [CodexUserInput]) {
        guard !inputs.isEmpty else {
            refuseAttachment(L10n.string("Context unavailable"))
            return
        }
        dropAttachmentNotice()
        for input in inputs where !attachments.contains(input) { attachments.append(input) }
    }

    func replaceAttachment(at index: Int, withMarkedUp copy: URL) {
        guard attachments.indices.contains(index), case .localImage = attachments[index],
              let marked = CodexUserInput.localAttachment(for: copy) else { return }
        attachments[index] = marked
    }

    func insertMention(_ match: WorkspaceFileMatch, replacing token: ComposerMentionToken) -> ComposerMentionEdit? {
        guard let mention = CodexUserInput.localMention(for: match.url) else { return nil }
        let edited = ComposerMentions.removing(token, from: text)
        if let edited { text = edited.text }
        if !attachments.contains(mention) { attachments.append(mention) }
        return ComposerMentionEdit(caret: edited?.caret)
    }

    @discardableResult
    func attachFiles(_ urls: [URL], policy: HarnessComposerInputPolicy, takesFolders: Bool = true,
                     isDirectory: (URL) -> Bool = ComposerAttachmentIntake.isDirectory) -> Bool {
        let result = ComposerAttachmentIntake.inputs(forFiles: urls, policy: policy, takesFolders: takesFolders,
                                                     isDirectory: isDirectory)
        let added = result.inputs.filter { !attachments.contains($0) }
        attachments += added
        if let notice = result.notice {
            refuseAttachment(notice)
        } else if !result.inputs.isEmpty {
            dropAttachmentNotice()
        }
        return result.notice == nil
    }

    @discardableResult
    func attachPastedImage(policy: HarnessComposerInputPolicy,
                           png: @escaping @Sendable () -> Data?) -> Task<Void, Never>? {
        guard policy.takesPastedImages else {
            refuseAttachment(L10n.string("Unsupported attachment type"))
            return nil
        }
        let work = attaching.begin()
        return Task { await attachPastedImage(png, as: work) }
    }

    func attachPastedImage(_ png: @escaping @Sendable () -> Data?, as begun: Int? = nil) async {
        let work = begun ?? attaching.begin()
        let stored = await Task.detached(priority: .userInitiated) {
            png().flatMap { try? ComposerAttachmentIntake.storePastedImage($0) }
        }.value
        guard attaching.holds(work) else { return }
        guard let image = stored.flatMap(CodexUserInput.localAttachment(for:)) else {
            refuseAttachment(L10n.string("The pasted image could not be attached."))
            return attaching.end(work, succeeded: false)
        }
        attachments.append(image)
        dropAttachmentNotice()
        attaching.end(work)
    }
}

extension TaskComposerDraft: ComposerDraftEditing {}

extension NewTaskDraft: ComposerDraftEditing {}
