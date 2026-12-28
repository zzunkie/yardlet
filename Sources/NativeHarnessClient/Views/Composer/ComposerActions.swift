import SwiftUI

@MainActor
struct ComposerActions {
    var send: (HarnessUserInput) -> Void = { _ in }
    var planLimit: ((CodexComposerAction) -> PlanLimit?)?
    var switchAccount: (() -> (() -> Void)?)?
    var sendOnce: ((CodexComposerAction, PlanLimit) -> Void)?
    var interrupt: () -> Void = {}
    var submitCodex: ((CodexComposerDraft, CodexComposerAction) -> Void)? = nil
    var submitFollowUp: ((HarnessUserInput, CodexComposerAction) -> Void)? = nil

    var removeQueued: ((UUID) -> Void)? = nil
    var retryQueued: ((UUID) -> Void)? = nil
    var moveQueued: ((UUID, Int) -> Void)? = nil
    var sendQueuedNow: ((UUID) -> Void)? = nil
    var stopAndSendQueued: ((UUID) -> Void)? = nil
    var editQueued: ((UUID) -> CodexComposerDraft?)? = nil
    var resumeQueue: (() -> Void)? = nil

    var refreshProviderStatus: () async -> Void = {}
    var prepareModels: ((_ hasChoices: Bool) async -> Void)?
    var prepareProviderSettings: () async -> Void = {}
    var setProviderOption: (String, String) -> Void = { _, _ in }
    var selectCodexModel: (CodexModelSelection) -> Void = { _ in }
    var selectCodexRunLocation: (CodexRunLocation) -> Void = { _ in }
    var refreshConnectors: () async -> Void = {}
    var showHarnessSettings: ((HarnessSettingsSection) -> Void)? = nil

    var runCodexCommand: ((CodexComposerCommand) -> Void)? = nil
    var prepareCodexCommands: () async -> Void = {}

    var answerApproval: ((_ allowing: Bool) -> Bool)? = nil
    var approvalWaitSend: (() -> ApprovalWaitSend?)? = nil

    var escape: (() -> Void)? = nil
    var tab: (() -> Bool)? = nil

    var shape: [Bool] {
        [submitCodex != nil, submitFollowUp != nil, removeQueued != nil, retryQueued != nil, moveQueued != nil,
         sendQueuedNow != nil, stopAndSendQueued != nil, editQueued != nil, resumeQueue != nil, runCodexCommand != nil,
         escape != nil, tab != nil, showHarnessSettings != nil]
    }

    func apply(_ choice: ComposerSessionChoice) {
        switch choice {
        case let .codexModel(selection): selectCodexModel(selection)
        case let .codexRunLocation(location): selectCodexRunLocation(location)
        case let .providerOption(id, value): setProviderOption(id, value)
        }
    }
}
