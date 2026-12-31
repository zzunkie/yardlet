import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteNewTaskForm {
    let model: RemoteHostModel
    let draft: TaskComposerDraft
    var projectID: String? {
        didSet {
            if let projectNotice, draft.notice == projectNotice { draft.notice = nil }
            projectNotice = nil
            keepChoices()
        }
    }
    @ObservationIgnored private var projectNotice: String?
    private(set) var options: RemoteResponse?
    private(set) var harness: String? { didSet { keepChoices() } }
    private(set) var picks: [String: String] = [:] { didSet { keepChoices() } }
    var worktree: Bool? { didSet { keepChoices() } }
    private(set) var accountID: String? { didSet { keepChoices() } }
    private(set) var confirmedChoices: [String: String] = [:]
    var startConfirmation: RemoteSetting?
    private(set) var commands: [RemoteComposerCommand] = []
    private(set) var loadingCommands = false
    @ObservationIgnored private var commandContext: String?
    private(set) var optionReadID: UUID?
    private(set) var isReadSlow = false
    private var settledKey: OptionsKey?
    private var heldStart: HeldStart?
    private var pressedWords: String?
    @ObservationIgnored private var isLeft = false
    @ObservationIgnored private var keepsChoices = false
    @ObservationIgnored private var askedKeys: [OptionsKey] = []
    @ObservationIgnored private var readRefusal: (words: String, key: OptionsKey?)?
    @ObservationIgnored var openTask: ((String) -> Void)?

    @ObservationIgnored private let startLimit: Duration

    init(model: RemoteHostModel, draft: TaskComposerDraft, startLimit: Duration = .seconds(90)) {
        self.startLimit = startLimit
        self.model = model
        self.draft = draft
    }

    private var hasStart: Bool { draft.text.hasWords || !draft.hostMentions.isEmpty }

    private func restoreChoices() {
        guard !keepsChoices else { return }
        if hasStart, let kept = draft.startChoices {
            projectID = kept.projectID
            harness = kept.harness
            picks = kept.picks
            accountID = kept.accountID
            worktree = kept.worktree
        }
        keepsChoices = true
    }

    private func keepChoices() {
        guard keepsChoices else { return }
        draft.startChoices = RemoteStartChoices(projectID: projectID, harness: askedHarness, picks: picks, accountID: accountID,
                                                worktree: worktree)
    }

    struct OptionsKey: Equatable {
        var projectID: String?
        var harness: String?
        var picks: [String: String]
        var accountID: String?
        var connected: Bool
        var returns: Int
    }

    struct HeldStart: Equatable {
        var key: OptionsKey
        var worktree: Bool?
        var text: String
        var attachments: [CodexUserInput]
        var mentions: [WorkspaceFileMatch]
    }

    private var startNow: HeldStart {
        var key = optionsKey
        key.connected = true
        return HeldStart(key: key, worktree: worktree, text: draft.text, attachments: draft.attachments,
                         mentions: draft.hostMentions)
    }

    var isReadingOptions: Bool { optionReadID != nil || settledKey.map { $0 != optionsKey } == true }

    var isStarting: Bool { draft.isStartingTask }

    var isStartHeld: Bool { model.looksConnected && heldStart.map { $0 == startNow } == true }

    func dropHeldStart(ifChanged: Bool = false) {
        guard heldStart != nil, !ifChanged || !isStartHeld else { return }
        heldStart = nil
    }

    func leave() {
        isLeft = true
        dropHeldStart()
        if hasStart { keepChoices() } else { draft.startChoices = nil }
    }

    var optionsKey: OptionsKey {
        OptionsKey(projectID: projectID, harness: harness, picks: picks, accountID: accountID, connected: model.isConnected,
                   returns: model.newTaskReturns)
    }

    var projects: [RemoteProject] {
        var projects = model.projects.filter { $0.canCreateTask == true }
        if !projects.contains(where: { $0.kind == .chats }) {
            projects.append(RemoteProject(id: RemoteTaskProjection.chatsProjectID, name: L10n.string("Chats"), kind: .chats,
                                          canCreateTask: true))
        }
        return projects
    }

    var isChat: Bool { projectID == nil || projects.first { $0.id == projectID }?.kind == .chats }

    var heroKind: NewTaskHeroTitleKind {
        guard let project = projects.first(where: { $0.id == projectID }), project.kind != .chats else { return .noProject }
        return .workOn(project: NewTaskHeroTitleKind.shortened(project.name))
    }

    var chosenHarness: RemoteHarnessOption? {
        options?.harnesses?.first { $0.harness == (harness ?? options?.harness) }
    }

    var offersCommands: Bool {
        model.composerExtensions && chosenHarness?.harness == HarnessKind.claudeCode.rawValue
    }

    var commandRows: [ProviderComposerCommand] {
        commands.map { ProviderComposerCommand(name: $0.name, description: $0.description ?? "",
            argumentHint: $0.argumentHint ?? "", title: $0.title, group: $0.group) }
    }

    var harnessID: String? { harness ?? options?.harness ?? model.newTask?.harness }

    var harnessName: String? {
        if let name = chosenHarness?.harnessName { return name }
        return harness.map { HarnessKind(rawValue: $0).displayName } ?? model.newTask?.harnessName
    }

    var acceptsAttachments: Bool { chosenHarness?.acceptsImages == true || chosenHarness?.acceptsFiles == true }

    var canStart: Bool { canStart(saying: nil) }

    func canStart(saying words: String?) -> Bool {
        model.looksConnected && !isStarting
            && (hasStart || words?.hasWords == true)
    }

    var sessionOptions: ComposerSessionOptions {
        let settings = RemoteSettingPicks.lay(picks, over: options?.settings ?? [])
        var shown = RemoteTaskSettingsProjection.options(settings, task: RemoteTask(
            id: "", title: "", harness: harness ?? options?.harness ?? "claude-code",
            harnessName: chosenHarness?.harnessName ?? "", projectId: projectID, attention: .idle, lastActivityAt: 0))
        shown.isLoadingSettings = isReadSlow
        return shown
    }

    func appear() {
        isLeft = false
        restoreChoices()
        dropUnavailableProject()
        if projectID == nil {
            projectID = projects.first(where: { $0.kind != .chats })?.id
        }
    }

    func take(chosenProjectID chosen: String) -> Bool {
        guard projects.contains(where: { $0.id == chosen }) else { return false }
        restoreChoices()
        projectID = chosen
        return true
    }

    func dropUnavailableProject() {
        guard model.hasSnapshot, let projectID, !projects.contains(where: { $0.id == projectID }) else { return }
        let next = projects.first { $0.kind != .chats }
        self.projectID = next?.id
        guard draft.text.hasWords || !draft.attachments.isEmpty else { return }
        projectNotice = NewTaskDraft.projectIsGone(now: next?.name)
        draft.notice = projectNotice
    }

    func chooseHarness(_ id: String) {
        draft.notice = nil
        harness = id
        picks = [:]
        confirmedChoices = [:]
        accountID = nil
    }

    func chooseAccount(_ id: String) {
        accountID = id
        picks = [:]
        confirmedChoices = [:]
    }

    func choose(_ choice: ComposerSessionChoice) {
        guard case let .providerOption(id, value) = choice else { return }
        if options?.settings?.first(where: { $0.id == id })?.choices.first(where: { $0.value == value })?.confirm != nil {
            confirmedChoices[id] = value
        } else {
            confirmedChoices[id] = nil
        }
        clearModelDependentPicksIfNeeded(for: id)
        picks[id] = value
    }

    func pick(_ settingID: String, _ value: String) {
        clearModelDependentPicksIfNeeded(for: settingID)
        picks[settingID] = value
    }

    private func clearModelDependentPicksIfNeeded(for settingID: String) {
        let isModel = options?.settings?.first(where: { $0.id == settingID })?.role == "model" || settingID == "model"
        guard isModel else { return }
        for setting in options?.settings ?? [] where setting.role == "effort" || setting.role == "speed" {
            picks[setting.id] = nil
            confirmedChoices[setting.id] = nil
        }
        for id in ["fastMode", "serviceTier"] {
            picks[id] = nil
            confirmedChoices[id] = nil
        }
    }

    func confirmStart() {
        guard let setting = startConfirmation else { return }
        confirmedChoices[setting.id] = setting.value
        startConfirmation = nil
        start(saying: pressedWords)
    }

    func readOptions() async {
        guard model.isConnected else {
            settledKey = nil
            dropHeldStart(ifChanged: true)
            return
        }
        let requestID = UUID()
        optionReadID = requestID
        askedKeys = []
        let slow = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled, self?.optionReadID == requestID { self?.isReadSlow = true }
        }
        let starts = await readOptions(requestID)
        slow.cancel()
        guard optionReadID == requestID else { return }
        optionReadID = nil
        isReadSlow = false
        settledKey = Task.isCancelled ? nil : askedKeys.last
        if let held = heldStart, askedKeys.contains(held.key) { heldStart = nil }
        if starts { start(saying: pressedWords) }
    }

    private var askedHarness: String? {
        harness ?? (picks.isEmpty && accountID == nil ? nil : options?.harness)
    }

    private func readOptions(_ requestID: UUID) async -> Bool {
        var refused: RemoteError?
        askedKeys.append(optionsKey)
        var response = await model.response(to: .newTaskOptions(projectID: projectID, harness: askedHarness, settings: picks,
                                                                accountID: accountID, composer: model.composerExtensions))
        guard !Task.isCancelled, optionReadID == requestID else { return false }
        while !response.ok, let error = response.error, drop(refusedIn: error) {
            refused = refused ?? error
            askedKeys.append(optionsKey)
            response = await model.response(to: .newTaskOptions(projectID: projectID, harness: askedHarness, settings: picks,
                                                                accountID: accountID, composer: model.composerExtensions))
            guard !Task.isCancelled, optionReadID == requestID else { return false }
        }
        if let error = response.ok ? refused : response.error {
            let words = RemoteHostModel.message(for: error, host: model.name)
            readRefusal = (words, response.ok ? askedKeys.last : nil)
            model.commandError = words
        } else if let told = readRefusal, told.key == nil || told.key != askedKeys.last {
            readRefusal = nil
            if model.commandError == told.words { model.commandError = nil }
        }
        guard response.ok else { return false }
        let starts = refused == nil && isStartHeld && askedKeys.last == optionsKey
        options = response
        if commandContext != commandKey { commands = []; commandContext = nil }
        if worktree == nil || response.worktree == nil { worktree = response.worktree }
        return starts
    }

    private var isHarnessChosenHere: Bool {
        if case nil = harness { false } else { options != nil }
    }

    private func drop(refusedIn error: RemoteError) -> Bool {
        if case .harness? = error.reason, !isHarnessChosenHere, askedHarness != nil {
            harness = nil
            accountID = nil
            picks = [:]
            confirmedChoices = [:]
            return true
        }
        if error.reason == .account, accountID != nil {
            accountID = nil
            return true
        }
        guard error.reason == .setting, !picks.isEmpty else { return false }
        if let named = error.setting, picks[named] != nil {
            picks[named] = nil
            confirmedChoices[named] = nil
        } else {
            picks = [:]
            confirmedChoices = [:]
        }
        return true
    }

    private var commandKey: String {
        [projectID ?? "", harness ?? options?.harness ?? "", accountID ?? ""].joined(separator: "\n")
    }

    func loadCommands() async {
        guard !loadingCommands else { return }
        loadingCommands = true
        defer { loadingCommands = false }
        while commandContext != commandKey {
            let key = commandKey
            let reply = await model.response(to: .newTaskOptions(projectID: projectID, harness: harness ?? options?.harness,
                settings: picks, accountID: accountID, composer: true, readCommands: true))
            guard key == commandKey else { continue }
            guard reply.ok, reply.commands != nil || (harness ?? options?.harness) != HarnessKind.claudeCode.rawValue else { return }
            commands = reply.commands ?? []
            commandContext = key
        }
    }

    nonisolated static func choices(projectID: String, harness: String?, picks: [String: String], accountID: String?,
                                    worktree: Bool?) -> [String] {
        [projectID, harness ?? "", accountID ?? "", worktree.map { "\($0)" } ?? ""]
            + picks.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
    }

    private var chosen: [String] {
        Self.choices(projectID: projectID ?? RemoteTaskProjection.chatsProjectID, harness: askedHarness, picks: picks,
                     accountID: accountID, worktree: worktree)
    }

    func start() { start(saying: nil) }

    func start(saying pressed: String?) {
        guard canStart(saying: pressed) else { return }
        pressedWords = pressed
        guard model.isConnected, !isReadingOptions else {
            heldStart = startNow
            return
        }
        let projectID = projectID ?? RemoteTaskProjection.chatsProjectID
        if let setting = options?.settings?.first(where: { setting in
            setting.choices.first { $0.value == setting.value }?.confirm != nil
                && confirmedChoices[setting.id] != setting.value
        }) {
            startConfirmation = setting
            return
        }
        let draft = draft
        let model = model
        let words = (pressed ?? draft.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = RemoteComposerMentionIndex.message(words, mentions: draft.hostMentions)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = draft.attachments
        let mentions = draft.hostMentions
        let originalText = draft.text
        let holdsOnlyThis = originalText.trimmingCharacters(in: .whitespacesAndNewlines) == words
        var settings = picks
        for setting in options?.settings ?? [] where settings[setting.id] == nil { settings[setting.id] = setting.value }
        let selectedHarness = harness ?? options?.harness
        let selectedAccount = accountID
        let selectedWorktree = worktree
        let acceptsImages = chosenHarness?.acceptsImages == true
        let acceptsFiles = chosenHarness?.acceptsFiles == true
        let asking = (options?.settings ?? []).filter { setting in
            setting.choices.first { $0.value == settings[setting.id] }?.confirm != nil
        }
        let confirmed = !asking.isEmpty && asking.allSatisfy { confirmedChoices[$0.id] == settings[$0.id] }
        let chosen = chosen
        let messageID = draft.messageID(with: chosen + [words])
        let number = draft.beginStart()
        draft.startSending(words)
        let isAsChosen: @MainActor () -> Bool = { [weak self] in
            guard let self, !isLeft else { return true }
            return self.chosen == chosen
        }
        let sending = RemoteFileSending(draft: draft, messageID: messageID, isAsChosen: isAsChosen) { [weak self] in
            guard let self else { return false }
            return !isLeft && draft.isLatestStart(number) && self.chosen == chosen
        }
        Task {
            defer { draft.endStart(number) }
            guard let parts = await RemoteAttachments.prepare(attachments, for: model, acceptsImages: acceptsImages,
                                                             acceptsFiles: acceptsFiles, telling: draft,
                                                             sending: sending) else { return }
            let unanswered = !holdsOnlyThis ? model.mayHaveStarted : L10n.format(
                "%@ hasn't answered yet. You can start the task again unchanged: it won't start twice.", model.name)
            let limit = limitStart(number, saying: unanswered)
            defer { limit.cancel() }
            let request = RemoteRequest.createTask(RemoteTaskStart(
                projectID: projectID, text: text, harness: selectedHarness, settings: settings, worktree: selectedWorktree,
                images: parts.images, files: parts.files, accountID: selectedAccount, confirmed: confirmed,
                clientMessageID: messageID))
            let wentOut = model.isConnected
            let response = await model.answer(to: request, press: sending.press, isRepeatSafe: model.offersTaskIDs) {
                sending.goesOnAfterLoss
            }
            guard draft.isLatestStart(number) else { return }
            if model.commandError == unanswered { model.commandError = nil }
            guard response.ok, let taskID = response.taskId else {
                let isLost = response.error == RemoteHostModel.notConnected
                let mayBeRepeated = isLost && holdsOnlyThis && model.offersTaskIDs
                    && draft.awaitsAnswer(to: messageID) && self.chosen == chosen
                if mayBeRepeated {
                    model.commandError = unanswered
                } else if isLost, wentOut {
                    model.commandError = model.mayHaveStarted
                } else {
                    model.commandError = RemoteHostModel.message(for: response.error, host: model.name)
                }
                if let error = response.error, error.code == .notAllowed, error.reason != .terminal {
                    Task { await readOptions() }
                }
                return
            }
            guard draft.isStartingTask || draft.text == originalText else { return }
            draft.text = draft.unsentText()
            draft.attachments.removeAll { attachments.contains($0) }
            draft.hostMentions.removeAll { mentions.contains($0) }
            if !hasStart { draft.startChoices = nil }
            RemoteAttachments.discard(attachments)
            if let open = self.openTask { open(taskID) } else { model.select(.task(taskID)) }
        }
    }
}

extension RemoteNewTaskForm {
    private func limitStart(_ number: Int, saying words: String) -> Task<Void, Never> {
        Task { [model, draft, startLimit] in
            try? await Task.sleep(for: startLimit)
            guard !Task.isCancelled, model.offersTaskIDs, draft.isLatestStart(number) else { return }
            draft.endStart(number)
            model.commandError = words
        }
    }
}

extension RemoteHostModel {
    func newTaskHomeActivity() -> NewTaskHomeActivity {
        let mirror = sidebar
        let names = Dictionary(mirror.groups.flatMap { group in group.sessions.map { ($0.id, group.displayName) } },
                               uniquingKeysWith: { first, _ in first })
        var activity = NewTaskHomeActivity()
        activity.sessions = mirror.sessions
        activity.details = mirror.details
        activity.groups = mirror.groups
        activity.chats = mirror.chats
        activity.answerLine = { mirror.answerLines[$0] }
        activity.latestTurn = { mirror.latestTurns[$0] }
        activity.pullRequest = { mirror.pullRequests[$0] }
        activity.placeName = { names[$0.id] ?? L10n.string("Chats") }
        activity.onMarkRead = { [weak self] ids in self?.markRead(ids.map(\.uuidString)) }
        activity.notices = { [weak self] in
            NewTaskHomeListsProjection.usageNotices(
                choices: self?.remoteConnections.menuBarUsageChoices(for: HarnessCatalog.builtIns.map(\.id)) ?? [])
        }
        if offersHostSettings, hostSettings?.usage != nil {
            activity.usage = { [weak self] in
                self?.hostUsageOverview ?? TokenUsageOverview(days: [], limits: [], updatedAt: Date())
            }
            activity.onOpenUsage = { [weak self] in self?.openSettings(section: SettingsSection.usage.rawValue) }
        }
        return activity
    }
}
