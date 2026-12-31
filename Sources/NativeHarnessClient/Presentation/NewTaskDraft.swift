import Foundation
import Observation

@MainActor
@Observable
final class NewTaskDraft {
    var text = "" {
        didSet {
            if savedSelection != nil, !text.utf16.elementsEqual(oldValue.utf16) { savedSelection = nil }
            if suggestion != nil, !text.hasWords { suggestion = nil }
            if text != oldValue { leaving.textChanged(to: text); wasRestored = false; onChange?() }
        }
    }
    var suggestion: NewTaskSuggestionOrigin? { didSet { if suggestion != oldValue { onChange?() } } }
    var hostMentions: [WorkspaceFileMatch] = []
    var attachments: [CodexUserInput] = [] {
        didSet {
            guard attachments != oldValue else { return }
            if refusedAttachments, !oldValue.allSatisfy(attachments.contains) { clearFailure() }
            onChange?()
        }
    }
    var notice: String?
    @ObservationIgnored var attachmentNotice: String?
    @ObservationIgnored private var projectNotice: String?
    @ObservationIgnored private var leaving = SentWords()
    let attaching = WorkUnderWay()
    var workspaceURL: URL? { didSet { if workspaceURL != oldValue { onChange?() } } }
    var projectID: UUID? { didSet { if projectID != oldValue { onChange?() } } }
    var startsChat: Bool { workspaceURL == nil && hasPreparedWorkspace }

    struct ParentTask: Equatable, Sendable {
        let id: UUID
        let title: String
    }

    var parentTask: ParentTask?

    func choose(_ project: Project) {
        dropProjectNotice()
        parentTask = nil
        projectID = project.id
        workspaceURL = project.primaryRoot
    }

    func chooseChat() {
        dropProjectNotice()
        parentTask = nil
        workspaceURL = nil
        projectID = nil
        hasPreparedWorkspace = true
    }

    func startNested(under parent: SessionRecord, project: Project?, isChat: Bool) {
        if isChat || parent.isMovedToChats {
            chooseChat()
        } else {
            projectID = project?.id ?? parent.projectID
            workspaceURL = project?.primaryRoot ?? parent.originWorkspaceURL ?? parent.workspaceURL
            hasPreparedWorkspace = true
        }
        parentTask = ParentTask(id: parent.id, title: parent.title)
    }
    var harness: HarnessKind? { didSet { if harness != oldValue { onChange?() } } }

    func switchHarness(to next: HarnessKind) -> Bool {
        guard harness != next else { return false }
        harness = next
        notice = nil
        return true
    }
    var connectionSelection: [HarnessKind: String] = [:] {
        didSet { if connectionSelection != oldValue { onChange?() } }
    }
    private(set) var worktreeProjectIDs: Set<UUID> = [] {
        didSet { if worktreeProjectIDs != oldValue { onChange?() } }
    }
    var modelChoices: [HarnessKind: NewTaskModelChoice] = [:] {
        didSet { if modelChoices != oldValue { onChange?() } }
    }
    private(set) var wasRestored = false
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onPreparation: (() -> Void)?
    @ObservationIgnored private var savedSelection: NSRange?

    var selection: Range<String.Index>? {
        savedSelection.flatMap { Range($0, in: text) }
    }

    func rememberSelection(_ range: NSRange, in value: String) {
        guard value.utf16.elementsEqual(text.utf16), Range(range, in: text) != nil else { return }
        savedSelection = range
    }

    func takeSuggestedPrompt(_ prompt: String, project: Project?, harness: HarnessKind) {
        insertPrompt(prompt)
        if let project {
            projectID = project.id
            workspaceURL = project.primaryRoot
        }
        self.harness = harness
    }

    func takeReference(_ reference: String) {
        chooseChat()
        insertPrompt(reference)
    }

    func insertPrompt(_ prompt: String) {
        guard !prompt.isEmpty, !text.contains(prompt) else { return }
        let kept = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = kept.isEmpty ? prompt : kept + "\n\n" + prompt
    }

    func startsInNewWorktree(projectID: UUID?) -> Bool {
        projectID.map(worktreeProjectIDs.contains) ?? false
    }

    func setStartsInNewWorktree(_ startsInNewWorktree: Bool, projectID: UUID) {
        if startsInNewWorktree {
            worktreeProjectIDs.insert(projectID)
        } else {
            worktreeProjectIDs.remove(projectID)
        }
    }

    private var blockedLimit: PlanLimit?

    func hold(_ submission: Submission, at limit: PlanLimit) {
        guard pendingSubmission?.id == submission.id else { return }
        pendingSubmission = nil
        blockedLimit = limit
    }

    func planLimit(in connections: ProviderConnectionStore) -> PlanLimit? {
        guard let blockedLimit, let harness, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let choice = connections.choices(for: [harness]).first(where: { $0.id == blockedLimit.accountID }),
              connections.startsNewTasksAutomatically(for: harness) || choice.connection?.id == connections.selection[harness],
              let current = PlanLimit(choice, model: modelChoices[harness].flatMap {
                  AppModel.modelOption($0.providerOptions(for: harness), harness: harness)
              }), current == blockedLimit else { return nil }
        return current
    }

    private(set) var creationFailed = false
    private(set) var creationError: String?
    private var refusedAttachments = false
    private var pendingSubmission: Submission?
    private var hasPreparedWorkspace = false { didSet { if hasPreparedWorkspace != oldValue { onChange?() } } }

    var snapshot: HomeDraftSnapshot {
        HomeDraftSnapshot(text: text, workspaceURL: workspaceURL, projectID: projectID,
                          startsChat: startsChat ? true : nil,
                          harness: harness,
                          hasPreparedWorkspace: hasPreparedWorkspace,
                          connectionSelection: connectionSelection.isEmpty ? nil : connectionSelection,
                          attachments: attachments.isEmpty ? nil : attachments,
                          worktreeProjectIDs: worktreeProjectIDs.isEmpty ? nil : worktreeProjectIDs,
                          modelChoices: modelChoices.isEmpty ? nil : modelChoices,
                          suggestion: suggestion)
    }

    func apply(_ snapshot: HomeDraftSnapshot) {
        savedSelection = nil
        let callback = onChange
        onChange = nil
        text = snapshot.text
        attachments = snapshot.attachments ?? []
        notice = nil
        workspaceURL = snapshot.workspaceURL
        projectID = snapshot.projectID
        harness = snapshot.harness
        connectionSelection = snapshot.connectionSelection ?? [:]
        worktreeProjectIDs = snapshot.worktreeProjectIDs ?? []
        modelChoices = snapshot.modelChoices ?? [:]
        suggestion = snapshot.suggestion
        hasPreparedWorkspace = snapshot.hasPreparedWorkspace || snapshot.startsChat == true
        wasRestored = !text.isEmpty
        onChange = callback
    }

    var isCreating: Bool { pendingSubmission != nil }

    struct Submission {
        let id = UUID()
        let taskID = UUID()
        let originalText: String
        var attachments: [CodexUserInput]
        let harness: HarnessKind
        let workspaceURL: URL?
        let projectID: UUID?
        let runtimeURL: URL
        var connection: ProviderConnection?
        var accountAssignment: AccountAssignment? = nil
        var startsInNewWorktree = false
        var providerOptions: [String: String] = [:]
        var suggestion: NewTaskSuggestionOrigin? = nil
        var titleOverride: String? = nil
        var selectsTask = true
        var isStillShown: @MainActor @Sendable () -> Bool = { true }
        var isCalledOff: @MainActor @Sendable () -> Bool = { false }
        var windowID: UUID? = nil
        var sentByPerson = false
        var keepsFirstMessage = false
        var approvedLimit: PlanLimit? = nil
        var parentTaskID: UUID? = nil
        var takesDraftWorkspace = false
        var registersProject = false

        var startsChat: Bool { workspaceURL == nil }
        var prompt: String { originalText.trimmingCharacters(in: .whitespacesAndNewlines) }
        var title: String {
            titleOverride ?? suggestion?.title(for: prompt) ?? SessionTitleProjection.provisionalTitle(from: prompt)
        }
        var titleOrigin: SessionTitleOrigin? {
            titleOverride != nil || suggestion?.title(for: prompt) != nil ? .manual : nil
        }
    }

    func dropUnavailableProject(visible projects: [Project]) {
        guard workspaceURL != nil, let projectID, !projects.contains(where: { $0.id == projectID }) else { return }
        self.workspaceURL = projects.first?.primaryRoot
        self.projectID = projects.first?.id
        guard text.hasWords || !attachments.isEmpty else { return }
        projectNotice = Self.projectIsGone(now: projects.first?.name)
        notice = projectNotice
    }

    static func projectIsGone(now name: String?) -> String {
        guard let name else { return L10n.string("The chosen project is no longer available.") }
        return L10n.format("The chosen project is no longer available, so “%@” is selected.", name)
    }

    private func dropProjectNotice() {
        if let projectNotice, notice == projectNotice { notice = nil }
        projectNotice = nil
    }

    func prepare(defaultProject: Project?, availableHarnesses: [HarnessKind]) {
        prepare(
            defaultWorkspaceURL: defaultProject?.primaryRoot,
            defaultProjectID: defaultProject?.id,
            availableHarnesses: availableHarnesses
        )
    }

    func prepare(
        defaultWorkspaceURL: URL?,
        defaultProjectID: UUID? = nil,
        availableHarnesses: [HarnessKind]
    ) {
        let previous = snapshot
        let callback = onChange
        onChange = nil
        defer {
            onChange = callback
            if snapshot != previous { onPreparation?() }
        }
        if !hasPreparedWorkspace {
            if workspaceURL == nil {
                workspaceURL = defaultWorkspaceURL
                projectID = defaultProjectID
            }
            hasPreparedWorkspace = true
        }
        if let harness, HarnessCatalog.descriptor(for: harness)?.isPrimaryCodingHarness == false { self.harness = nil }
        if harness == nil { harness = availableHarnesses.first }
    }

    func canCreate(runtimeURL: URL?, saying words: String? = nil) -> Bool {
        (workspaceURL != nil || startsChat) && harness != nil && runtimeURL != nil
            && (words ?? text).hasWords && !isCreating
    }

    func beginSubmission(
        runtimeURL: URL?,
        connection: ProviderConnection? = nil,
        startsInNewWorktree: Bool = false,
        saying words: String? = nil
    ) -> Submission? {
        guard canCreate(runtimeURL: runtimeURL, saying: words), let harness, let runtimeURL else { return nil }
        let submission = Submission(
            originalText: words ?? text, attachments: attachments, harness: harness, workspaceURL: workspaceURL,
            projectID: workspaceURL == nil ? nil : projectID, runtimeURL: runtimeURL, connection: connection,
            startsInNewWorktree: workspaceURL != nil && startsInNewWorktree,
            providerOptions: modelChoices[harness]?.providerOptions(for: harness) ?? [:],
            suggestion: suggestion, sentByPerson: true, parentTaskID: parentTask?.id,
            registersProject: workspaceURL != nil && (parentTask == nil || projectID != nil)
        )
        blockedLimit = nil
        notice = nil
        pendingSubmission = submission
        leaving.begin(submission.prompt, in: text)
        clearFailure()
        return submission
    }

    func clearFailure() {
        creationFailed = false
        creationError = nil
        refusedAttachments = false
    }

    func fail(_ submission: Submission, with error: any Error) {
        guard pendingSubmission?.id == submission.id else { return }
        complete(submission, succeeded: false, error: error.localizedDescription)
        refusedAttachments = error is AttachmentRefusal
        if refusedAttachments, !submission.attachments.allSatisfy(attachments.contains) { clearFailure() }
    }

    func complete(_ submission: Submission, succeeded: Bool, error: String? = nil) {
        guard pendingSubmission?.id == submission.id else { return }
        pendingSubmission = nil
        creationFailed = !succeeded
        creationError = succeeded ? nil : error
        if succeeded, suggestion != nil, suggestion == submission.suggestion { suggestion = nil }
        if succeeded, parentTask != nil, parentTask?.id == submission.parentTaskID { parentTask = nil }
        guard succeeded, harness == submission.harness,
              workspaceURL?.standardizedFileURL == submission.workspaceURL?.standardizedFileURL else { return }
        text = leaving.rest(of: text)
        attachments.removeAll { submission.attachments.contains($0) }
        if text.isEmpty, attachments.isEmpty { notice = nil }
    }
}

extension NewTaskDraft {
    @discardableResult
    func leaveUnofferedModel(of harness: HarnessKind, on connection: ProviderConnection?,
                             catalogs: HarnessModelCatalogStore) -> Bool {
        guard !isCreating, var choice = modelChoices[harness],
              let model = AppModel.modelOption(choice.providerOptions(for: harness), harness: harness),
              catalogs.surelyLacks(model, harness: harness, connection: connection) else { return false }
        choice.model = nil
        choice.effort = nil
        choice.serviceTier = nil
        modelChoices[harness] = choice
        notice = L10n.format("This account doesn't offer %@, so the default model is selected.",
                             HarnessModelCatalogStore.modelName(model, harness: harness))
        return true
    }

    func refusesAttachments(options: ComposerSessionOptions?) -> Bool {
        guard !attachments.isEmpty, let options, options.submission == .providerInput,
              case let .refuse(why) = options.input.submission(for: .init(inputs: [.text(text)] + attachments))
        else { return false }
        refuseAttachment(why)
        return true
    }
}
