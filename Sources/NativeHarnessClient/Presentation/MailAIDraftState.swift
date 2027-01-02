import Foundation
import Observation

struct MailDraftSnapshot: Equatable, Sendable {
    var body: String
    var htmlBody: String?
    var inlineImages: [MailInlineImage]
    var appliedSignature: String?

    init(from composition: MailComposition) {
        body = composition.body
        htmlBody = composition.htmlBody
        inlineImages = composition.inlineImages
        appliedSignature = composition.appliedSignature
    }

    func restore(into composition: inout MailComposition) {
        composition.body = body
        composition.htmlBody = htmlBody
        composition.inlineImages = inlineImages
        composition.appliedSignature = appliedSignature
    }
}

struct MailAIDraftAttribution: Equatable, Sendable {
    var harnessID: String
    var name: String
}

@MainActor @Observable
final class MailAIDraftState {
    var isPrompting = false
    var promptText = ""
    var selectedHarnessID: String?
    var isDrafting = false
    var errorMessage: String?
    var attribution: MailAIDraftAttribution?
    var undoSnapshot: MailDraftSnapshot?
    var draftRevision = 0
    @ObservationIgnored var task: Task<Void, Never>?

    func openPrompt(defaultHarnessID: String?) {
        errorMessage = nil
        if selectedHarnessID == nil { selectedHarnessID = defaultHarnessID }
        isPrompting = true
    }

    func closePrompt() {
        cancel()
        isPrompting = false
        errorMessage = nil
    }

    func cancel() {
        task?.cancel()
        task = nil
        isDrafting = false
    }

    func clear() {
        cancel()
        isPrompting = false
        promptText = ""
        errorMessage = nil
        attribution = nil
        undoSnapshot = nil
    }

    func applyDraft(_ draftedText: String, attribution: MailAIDraftAttribution,
                    into composition: inout MailComposition, signature: String?) {
        let hadPrior = Self.hasMeaningfulUserText(in: composition)
        undoSnapshot = hadPrior ? MailDraftSnapshot(from: composition) : nil
        let existingQuote = Self.extractQuotedTail(from: composition)
        var nextBody = draftedText
        if let sig = signature.flatMap(MailSignaturesStore.normalized) {
            nextBody += MailSignatureFormatter.plainBlock(for: sig)
            composition.appliedSignature = sig
        } else {
            composition.appliedSignature = nil
        }
        if let existingQuote {
            nextBody += "\n\n" + existingQuote
        }
        composition.body = nextBody
        composition.htmlBody = nil
        composition.inlineImages = []
        self.attribution = attribution
        errorMessage = nil
        isPrompting = false
        draftRevision += 1
    }

    @discardableResult
    func undo(into composition: inout MailComposition) -> Bool {
        guard let snapshot = undoSnapshot else { return false }
        snapshot.restore(into: &composition)
        undoSnapshot = nil
        attribution = nil
        errorMessage = nil
        draftRevision += 1
        return true
    }

    static func hasMeaningfulUserText(in composition: MailComposition) -> Bool {
        let withoutSig = MailSignatureFormatter.removingAppliedSignature(from: composition).body
        let withoutQuote = MailQuoteSplit.strippingQuotedTail(from: withoutSig, kind: composition.kind)
        return !withoutQuote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !composition.inlineImages.isEmpty
    }

    static func extractQuotedTail(from composition: MailComposition) -> String? {
        let body = MailSignatureFormatter.removingAppliedSignature(from: composition).body
        return MailQuoteSplit.split(body: body, kind: composition.kind).quoted
    }
}
