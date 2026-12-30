import SwiftUI
import YardletRemote

struct RemoteScheduleList: View {
    let model: RemoteHostModel
    var now: Date = Date()
    var body: some View {
        if model.schedules.canEdit {
            @Bindable var state = model.schedules.window
            ScheduledTaskList(
                schedules: model.schedules.definitions, sessionJobs: model.schedules.sessionJobs,
                selection: selection, startingIDs: Set(model.schedules.starting.compactMap(UUID.init(uuidString:))),
                now: now, nextRun: model.schedules.nextRun,
                taskTitle: { [context = model.schedules.context] in context.task($0)?.title },
                expandedSections: $state.expandedSections,
                onBack: { model.showsSchedules = false; model.select(.none) }, actions: model.schedules.actions, calendar: model.schedules.calendar)
        } else { LegacyRemoteScheduleList(model: model) }
    }
    private var selection: UUID? {
        if case let .schedule(id) = model.selection { return UUID(uuidString: id) }
        return nil
    }
}

struct RemoteScheduleDetail: View {
    let model: RemoteHostModel
    let schedule: RemoteSchedule
    var now: Date = Date()
    var body: some View {
        if let definition = schedule.localDefinition {
            ScheduledTaskDetail(schedule: definition, nextRun: model.schedules.nextRun(definition),
                                isStarting: model.schedules.starting.contains(schedule.id), now: now,
                                context: model.schedules.context, actions: model.schedules.actions, calendar: model.schedules.calendar)
        } else { LegacyRemoteScheduleDetail(model: model, schedule: schedule) }
    }
}

struct RemoteScheduleSheets: ViewModifier {
    let model: RemoteHostModel
    func body(content: Content) -> some View {
        @Bindable var state = model.schedules.window
        content
            .sheet(item: $state.editor) { request in RemoteScheduleEditor(model: model, request: request) }
            .alert(L10n.string("Delete scheduled task?"), isPresented: Binding(
                get: { state.pendingDelete != nil }, set: { if !$0 { state.pendingDelete = nil } })) {
                Button(L10n.string("Delete"), role: .destructive) {
                    if let id = state.pendingDelete { model.schedules.delete([id], completedOnly: false) }
                    state.pendingDelete = nil
                }
                Button(L10n.string("Cancel"), role: .cancel) { state.pendingDelete = nil }
            } message: {
                Text(L10n.format("“%@” will not run again. The tasks its runs started stay in the sidebar.",
                                 state.pendingDelete.flatMap { model.schedules.schedule($0.uuidString)?.name } ?? ""))
            }
            .alert(L10n.format("Delete %lld completed scheduled tasks?", Int64(state.pendingDeleteCompleted?.count ?? 0)),
                   isPresented: Binding(get: { state.pendingDeleteCompleted != nil },
                                        set: { if !$0 { state.pendingDeleteCompleted = nil } })) {
                Button(L10n.string("Delete"), role: .destructive) {
                    if let ids = state.pendingDeleteCompleted { model.schedules.delete(ids, completedOnly: true) }
                    state.pendingDeleteCompleted = nil
                }
                Button(L10n.string("Cancel"), role: .cancel) { state.pendingDeleteCompleted = nil }
            } message: {
                Text(L10n.string("They ran once and will not run again. The tasks their runs started stay in the sidebar."))
            }
    }
}

private struct RemoteScheduleOptionsKey: Equatable {
    let place: ScheduleDraft.Place
    let harness: HarnessKind?
    let accountID: String?
    let settings: [String: String]
    let connected: Bool
    let reading: Int

    init(_ draft: ScheduleDraft, settings: [String: String], connected: Bool, reading: Int) {
        place = draft.place
        harness = draft.harness
        accountID = draft.accountID
        self.settings = settings
        self.connected = connected
        self.reading = reading
    }
}

struct RemoteScheduleEditor: View {
    let model: RemoteHostModel
    let request: ScheduledTasksWindowState.EditorRequest
    var loadsOptions = true
    @State private var options: RemoteResponse?
    @State private var settings: [String: String] = [:]
    @State private var hasPicked = false
    @State private var pending: ScheduledTask?
    @State private var confirmation: RemoteSetting.Confirmation?
    @State private var saving = false
    @State private var validatedOptions: RemoteScheduleOptionsKey?
    @State private var consentedOptions: RemoteScheduleOptionsKey?
    @State private var editorError: String?
    @State private var refusal: String?
    @State private var reading = 0

    init(model: RemoteHostModel, request: ScheduledTasksWindowState.EditorRequest, initialOptions: RemoteResponse? = nil, loadsOptions: Bool = true) {
        self.model = model
        self.request = request
        self.loadsOptions = loadsOptions
        _options = State(initialValue: initialOptions)
        _validatedOptions = State(initialValue: initialOptions == nil ? nil :
            RemoteScheduleOptionsKey(request.draft, settings: [:], connected: model.isConnected, reading: 0))
    }

    var body: some View {
        ScheduledTaskEditor(
            draft: request.draft, existing: request.existing, projects: model.sidebar.projects,
            tasks: model.sidebar.sessions.sorted { $0.updatedAt > $1.updatedAt },
            destinationChoices: { draft in AnyView(RemoteScheduleDestination(model: model, draft: draft, options: $options, settings: $settings, hasPicked: $hasPicked,
                    validatedOptions: $validatedOptions, consentedOptions: $consentedOptions, editorError: $editorError,
                    refusal: $refusal, reading: reading,
                    existing: request.existing.flatMap { model.schedules.schedule($0.id.uuidString) }, loadsOptions: loadsOptions)) },
            calendar: model.schedules.calendar,
            projectName: { task in model.projects.first { $0.id == task.projectID?.uuidString }?.name ?? L10n.string("Chats") },
            onCancel: { model.schedules.window.editor = nil }, onSave: save,
            canSave: { draft in
                model.isConnected && (draft.mode == .continueTask ||
                    validatedOptions == RemoteScheduleOptionsKey(draft, settings: settings, connected: model.isConnected, reading: reading))
            }, errorMessage: editorError)
            .environment(\.timeZone, model.schedules.calendar.timeZone)
            .disabled(saving)
            .alert(confirmation?.title ?? "", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil; pending = nil } })) {
                Button(confirmation?.button ?? L10n.string("Continue")) {
                    if let pending { send(pending, confirmed: true) }
                    pending = nil
                    confirmation = nil
                }
                Button(L10n.string("Cancel"), role: .cancel) { confirmation = nil; pending = nil }
            } message: { Text(confirmation?.message ?? "") }
    }

    private func save(_ schedule: ScheduledTask) {
        guard !saving else { return }
        if schedule.destination.mode == .newTask {
            guard let options, options.ok else { return }
            for setting in options.settings ?? [] {
                let value = settings[setting.id] ?? setting.value
                if let question = setting.choices.first(where: { $0.value == value })?.confirm {
                    if let consentedOptions, consentedOptions == validatedOptions {
                        send(schedule, confirmed: true)
                        return
                    }
                    pending = schedule
                    confirmation = question
                    return
                }
            }
        }
        send(schedule, confirmed: false)
    }

    private func send(_ schedule: ScheduledTask, confirmed: Bool) {
        var picks = settings
        for setting in options?.settings ?? [] where picks[setting.id] == nil { picks[setting.id] = setting.value }
        let edited = model.schedules.edited(schedule, openedAs: request.existing, picks: picks, hasPicked: hasPicked)
        var schedule = edited.schedule
        if schedule.destination.workspacePath != "yardlet-host-folder" { schedule.destination.workspacePath = nil }
        guard let definition = try? JSONEncoder().encode(schedule) else { return }
        let isNewTask = schedule.destination.mode == .newTask
        saving = true
        editorError = nil
        model.request(.saveScheduledTask(scheduleID: request.existing?.id.uuidString, definition: definition,
                                         settings: edited.picks, confirmed: confirmed)) { response in
            saving = false
            model.schedules.refused(response)
            if !response.ok {
                let words = model.schedules.refusal(response.error, of: request.existing)
                editorError = words
                if response.error?.code == .notAllowed, isNewTask {
                    refusal = words
                    reading += 1
                }
            }
            if response.ok {
                model.schedules.window.editor = nil
                model.schedules.load()
                if let id = response.scheduleId { model.select(.schedule(id)) }
            }
        }
    }
}

private struct RemoteScheduleDestination: View {
    let model: RemoteHostModel
    @Binding var draft: ScheduleDraft
    @Binding var options: RemoteResponse?
    @Binding var settings: [String: String]
    @Binding var hasPicked: Bool
    @Binding var validatedOptions: RemoteScheduleOptionsKey?
    @Binding var consentedOptions: RemoteScheduleOptionsKey?
    @Binding var editorError: String?
    @Binding var refusal: String?
    let reading: Int
    let existing: RemoteSchedule?
    let loadsOptions: Bool
    @State private var seeded = false

    private var projectID: String { if case let .project(id) = draft.place { return id.uuidString }; return RemoteTaskProjection.chatsProjectID }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                label(L10n.string("Project"))
                Picker(L10n.string("Project"), selection: $draft.place) {
                    ForEach(model.sidebar.projects) { Text($0.name).tag(ScheduleDraft.Place.project($0.id)) }
                    if case let .folder(path) = draft.place {
                        Text(existing?.projectName ?? L10n.string("Project")).tag(ScheduleDraft.Place.folder(path))
                    }
                    Divider()
                    Text(L10n.string("Chat (no project)")).tag(ScheduleDraft.Place.chat)
                }.labelsHidden().frame(maxWidth: 300, alignment: .leading)
            }
            if options?.worktree != nil {
                GridRow {
                    label(L10n.string("Runs in"))
                    Picker(L10n.string("Runs in"), selection: $draft.startsInNewWorktree) {
                        Text(L10n.string("Local")).tag(false)
                        Text(L10n.string("New worktree")).tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            GridRow {
                label(L10n.string("Harness"))
                Picker(L10n.string("Harness"), selection: Binding(get: { draft.harness }, set: {
                    draft.harness = $0; draft.accountID = nil; draft.modelChoice = nil
                    settings = [:]; options = nil
                })) {
                    if let harness = draft.harness,
                       !(options?.harnesses ?? []).contains(where: { $0.harness == harness.rawValue }) {
                        Text(harness.displayName).tag(HarnessKind?.some(harness))
                    }
                    ForEach(options?.harnesses ?? [], id: \.harness) { harness in
                        Text(harness.harnessName).tag(HarnessKind?.some(HarnessKind(rawValue: harness.harness)))
                    }
                }.labelsHidden().frame(maxWidth: 300, alignment: .leading)
            }
            if let selectedAccountID {
                GridRow {
                    label(L10n.string("Account"))
                    Picker(L10n.string("Account"), selection: Binding(
                        get: { draft.accountID ?? selectedAccountID },
                        set: { id in
                            guard id != (draft.accountID ?? selectedAccountID) else { return }
                            draft.accountID = id
                            draft.modelChoice = nil
                            settings = [:]
                            editorError = nil
                        })) {
                        if !accountChoices.contains(where: { $0.id == selectedAccountID }) {
                            Text(options?.scheduleAccountName ?? existing?.accountName ?? L10n.string("Account"))
                                .tag(selectedAccountID)
                                .disabled(true)
                        }
                        ForEach(accountChoices, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 300, alignment: .leading)
                }
            }
            if !(options?.settings ?? []).isEmpty {
                GridRow {
                    label(L10n.string("Model"))
                    HStack(spacing: 6) {
                        let controls = RemoteTaskSettingsProjection.options(currentSettings, task: nil)
                        ComposerSessionControls(options: controls, placement: .trailing, isDisabled: !optionsAreCurrent, onChoose: choose, onPrepare: {})
                        ComposerSessionControls(options: controls, placement: .leading, isDisabled: !optionsAreCurrent, onChoose: choose, onPrepare: {})
                    }
                }
            }
        }
        .task(id: RemoteScheduleOptionsKey(draft, settings: settings, connected: model.isConnected, reading: reading)) {
            guard loadsOptions else { return }
            validatedOptions = nil
            guard model.isConnected else { return }
            editorError = refusal
            refusal = nil
            let requestKey = RemoteScheduleOptionsKey(draft, settings: settings, connected: model.isConnected, reading: reading)
            let response = await model.response(to: .scheduledTaskOptions(projectID: projectID, harness: draft.harness?.rawValue, settings: settings, scheduleID: existing?.id, accountID: draft.accountID))
            guard !Task.isCancelled else { return }
            if response.ok {
                options = response
                if !seeded {
                    seeded = true
                    if existing == nil { draft.startsInNewWorktree = response.worktree ?? false }
                    if let choice = draft.modelChoice {
                        for setting in response.settings ?? [] {
                            let value: String? = switch setting.role {
                            case "model": choice.model
                            case "effort": choice.effort
                            case "permission": draft.harness == .codex ? choice.codexRunLocation.rawValue : choice.permissionMode
                            case "speed":
                                if setting.choices.map(\.value) == ["off", "on"] {
                                    choice.serviceTier.map { $0 == "default" || $0 == "off" ? "off" : "on" }
                                } else {
                                    choice.serviceTier
                                }
                            default: nil
                            }
                            if let value, setting.choices.contains(where: { $0.value == value }) { settings[setting.id] = value }
                        }
                    }
                }
                if draft.harness == nil, let harness = response.harness { draft.harness = HarnessKind(rawValue: harness) }
                if response.worktree == nil, case .project = draft.place { draft.startsInNewWorktree = false }
                validatedOptions = requestKey
            } else {
                editorError = RemoteHostModel.message(for: response.error, host: model.name)
                model.schedules.refused(response)
                if !settings.isEmpty, response.refusesSetting {
                    refusal = editorError
                    if let named = response.error?.setting, settings[named] != nil { settings[named] = nil } else { settings = [:] }
                    if settings.isEmpty { hasPicked = false }
                }
            }
        }
    }
    private var accountChoices: [RemoteAccount] {
        (options?.accounts ?? []).filter { $0.available != false }
    }
    private var selectedAccountID: String? { draft.accountID ?? options?.accountId }
    private var optionsAreCurrent: Bool {
        validatedOptions == RemoteScheduleOptionsKey(draft, settings: settings, connected: model.isConnected, reading: reading)
    }
    private var currentSettings: [RemoteSetting] {
        (options?.settings ?? []).map { setting in
            var setting = setting
            setting.value = settings[setting.id] ?? setting.value
            return setting
        }
    }
    private func choose(_ choice: ComposerSessionChoice) {
        if case let .providerOption(id, value) = choice {
            let isModel = options?.settings?.first(where: { $0.id == id })?.role == "model" || id == "model"
            if isModel {
                for setting in options?.settings ?? [] where setting.role == "effort" || setting.role == "speed" {
                    settings[setting.id] = nil
                }
                settings["fastMode"] = nil
                settings["serviceTier"] = nil
            }
            settings[id] = value
            hasPicked = true
            if options?.settings?.first(where: { $0.id == id })?.choices.first(where: { $0.value == value })?.confirm != nil {
                consentedOptions = RemoteScheduleOptionsKey(draft, settings: settings, connected: model.isConnected, reading: reading)
            }
        }
    }
    private func label(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondaryText).gridColumnAlignment(.trailing)
    }
}
