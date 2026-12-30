import Foundation
import YardletAgentTools

extension AppModel: TaskSuggestionToolHandling {
    func callTaskSuggestionTool(named name: String, arguments: ToolJSON, sessionID: UUID) async -> AgentToolResult {
        let arguments = JSONValue(arguments)
        var place: String?
        if name == TaskSuggestionToolCatalog.spawnTask,
           case let .success(suggestion) = TaskSuggestionToolCall.suggestion(from: arguments) {
            switch await suggestedPlaceCheck(suggestion, caller: sessionID) {
            case let .success(words): place = words
            case let .failure(refusal): return .error(refusal.message)
            }
        }
        return TaskSuggestionToolCall.respond(to: name, arguments: arguments, taskID: sessionID,
                                              store: taskSuggestions, place: place)
    }

    private struct PlaceRefusal: Error {
        let message: String
    }

    private func suggestedPlaceCheck(_ suggestion: TaskSuggestionToolCall.Suggestion,
                                     caller: UUID) async -> Result<String?, PlaceRefusal> {
        if suggestion.startsAsChat { return .success("as a chat with no project, nested under this one") }
        if let cwd = suggestion.cwd {
            let workspace = store.sessions.first { $0.id == caller }?.workspaceURL
            let folder = URL(filePath: cwd, directoryHint: .isDirectory)
            guard reaches(folder, from: workspace) else {
                return .failure(PlaceRefusal(message:
                    "cwd \"\(cwd)\" is on another computer and in none of the person's projects. Omit cwd to use the "
                    + "current project."))
            }
            guard await DiskLook.answer(at: folder, { DiskLook.holdsFolder(folder) }) else {
                return .failure(PlaceRefusal(message:
                    "cwd \"\(cwd)\" does not exist or is not a directory. Omit cwd to use the current project."))
            }
            return .success("in \(cwd), nested under this one")
        }
        guard let reference = suggestion.parentTaskReference else { return .success(nil) }
        let id = reference == TaskSuggestionToolCatalog.selfReference ? caller : UUID(uuidString: reference)
        guard let id, id != caller else { return .success(nil) }
        if let parent = store.sessions.first(where: { $0.id == id }) {
            let project = project(for: parent).map { " in \($0.name)" } ?? ""
            return .success("nested under task \(id.uuidString) (\(parent.title))\(project)")
        }
        if store.archivedSessions == nil { try? await store.loadArchivedSessions() }
        if store.archivedSessions?.contains(where: { $0.id == id }) == true {
            return .failure(PlaceRefusal(message: "Task \(reference) is archived, so nothing can start under it. Omit "
                + "parent_task_id to start it under this task, or name an open task from list_tasks."))
        }
        return .failure(PlaceRefusal(message: "No task \(reference). list_tasks gives the task ids; omit "
            + "parent_task_id to start it under this task."))
    }

    func recordSuggestedTaskStart(_ origin: NewTaskSuggestionOrigin, startedTask: SessionRecord) async {
        taskSuggestions.markStarted(origin.suggestionID, in: origin.sourceTaskID, startedTaskID: startedTask.id)
        let parent = origin.parentTaskID ?? origin.sourceTaskID
        guard store.sessions.contains(where: { $0.id == parent }) else { return }
        _ = try? await store.linkParents([startedTask.id: parent])
    }

    func dismissTaskSuggestion(_ suggestionID: String, in taskID: UUID) {
        taskSuggestions.dismiss(suggestionID, in: taskID)
    }

    func suggestedTaskStart(for suggestion: ConversationTaskSuggestion,
                            from source: SessionRecord) -> Result<SuggestedTaskStart, SuggestedTaskStartFailure> {
        var parent = source
        if let id = suggestion.parentTaskID, id != source.id {
            guard let named = store.sessions.first(where: { $0.id == id }) else {
                return .failure(SuggestedTaskStartFailure(message:
                    L10n.string("The task it would start under is no longer open in Yardlet.")))
            }
            parent = named
        }
        if let cwd = suggestion.cwd, !reaches(URL(filePath: cwd, directoryHint: .isDirectory), from: source.workspaceURL) {
            return .failure(SuggestedTaskStartFailure(message: L10n.string("Path is outside the task workspace")))
        }
        let draft = composerDrafts.home
        let place = SuggestedTaskPlace.of(suggestion, from: parent, in: projects.projects,
                                          worktreeByDefault: { draft.startsInNewWorktree(projectID: $0) },
                                          isRepository: { RememberedFolders.shared.isInRepository($0) })
        return .success(SuggestedTaskStart(parent: parent, place: place))
    }

    private func noteGoneFolder(of choice: TaskSuggestionStartChoice, for suggestionID: String, in sourceID: UUID) {
        guard let folder = choice.place.folder, !RememberedFolders.shared.isFolder(folder),
              taskSuggestions.progress(of: suggestionID, in: sourceID)?.isUnderWay != true else { return }
        taskSuggestions.setProgress(.failed(Self.goneFolderMessage(folder)), of: suggestionID, in: sourceID)
    }

    private static func goneFolderMessage(_ folder: URL) -> String {
        L10n.format("The folder %@ is no longer there.", ProjectSidebarPresentation.displayPath(for: folder))
    }

    func refreshSuggestedFolder(of suggestion: ConversationTaskSuggestion, from sourceID: UUID) async {
        guard let source = store.sessions.first(where: { $0.id == sourceID }) else { return }
        guard let cwd = suggestion.cwd else {
            guard case let .success(start) = suggestedTaskStart(for: suggestion, from: source) else { return }
            if let folder = start.place.folder { await RememberedFolders.shared.refresh(folder) }
            return
        }
        let folder = URL(filePath: cwd, directoryHint: .isDirectory).standardizedFileURL
        if reaches(folder, from: source.workspaceURL) { await RememberedFolders.shared.refresh(folder) }
    }

    func reaches(_ folder: URL, from workspace: URL?) -> Bool {
        WorkspaceFileLocation.isHere(folder, from: [workspace].compactMap { $0 } + projects.projects.flatMap(\.roots))
    }

    struct SuggestedTaskStartFailure: Error {
        let message: String
    }

    func suggestedTaskOptions(harness: HarnessKind, parent: SessionRecord) -> [String: String] {
        harness == parent.harness
            ? Self.inheritedOptions(parent.providerOptions, harness: harness, chosen: [:])
            : Self.permissionOptions(for: harness, level: sessionToolPermission(of: parent))
    }

    func suggestedTaskConnection(harness: HarnessKind, parent: SessionRecord) -> ProviderConnection? {
        harness == parent.harness ? parent.connection : connections.selected(for: harness)
    }

    func suggestedTaskChoice(for suggestion: ConversationTaskSuggestion, start: SuggestedTaskStart,
                             in sourceID: UUID) -> TaskSuggestionStartChoice {
        taskSuggestions.choice(of: suggestion.id, in: sourceID) ?? TaskSuggestionStartChoice(
            harness: start.parent.harness,
            providerOptions: suggestedTaskOptions(harness: start.parent.harness, parent: start.parent),
            place: start.place,
            connection: suggestedTaskConnection(harness: start.parent.harness, parent: start.parent))
    }

    func suggestedTaskSettingsLabel(_ choice: TaskSuggestionStartChoice, for suggestion: ConversationTaskSuggestion) -> String {
        let options = TaskSuggestionStartOptions.sessionOptions(for: choice, catalogs: modelCatalogs)
        let isInRepository = choice.place.folder.map { RememberedFolders.shared.isInRepository($0) }
        let local = suggestion.startsInNewWorktree && isInRepository == false
        return [local ? L10n.string("Local") : nil, TaskSuggestionStartOptions.summary(harness: choice.harness, options: options)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    func suggestedTaskPlaceLabel(for suggestion: ConversationTaskSuggestion, start: SuggestedTaskStart,
                                 choice: TaskSuggestionStartChoice? = nil, from source: SessionRecord) -> String? {
        var words: [String] = []
        if start.parent.id != source.id { words.append(L10n.format("As a subtask of ‘%@’", start.parent.title)) }
        let place = choice?.place ?? start.place
        let moved = switch (place.folder, start.place.folder) {
        case let (chosen?, given?): !Project.isSamePath(chosen, given)
        case (nil, nil): false
        default: true
        }
        if suggestion.cwd != nil || suggestion.startsAsChat || moved {
            words.append(place.folder.map { L10n.format("Starts in %@", place.project?.name ?? $0.lastPathComponent) }
                ?? L10n.string("Chat (no project)"))
        }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    func startTaskSuggestion(_ suggestion: ConversationTaskSuggestion, from sourceID: UUID) async {
        await refreshSuggestedFolder(of: suggestion, from: sourceID)
        if let chosen = taskSuggestions.choice(of: suggestion.id, in: sourceID)?.place.folder {
            await RememberedFolders.shared.refresh(chosen)
        }
        guard let source = store.sessions.first(where: { $0.id == sourceID }),
              taskSuggestions.resolution(of: suggestion.id, in: sourceID) == nil,
              taskSuggestions.progress(of: suggestion.id, in: sourceID)?.isUnderWay != true else { return }
        let start: SuggestedTaskStart
        switch suggestedTaskStart(for: suggestion, from: source) {
        case let .success(value): start = value
        case let .failure(failure):
            taskSuggestions.setProgress(.failed(failure.message), of: suggestion.id, in: sourceID)
            return
        }
        let parent = start.parent
        let choice = suggestedTaskChoice(for: suggestion, start: start, in: sourceID)
        let harness = choice.harness, place = choice.place
        if let folder = place.folder, !RememberedFolders.shared.isFolder(folder) {
            taskSuggestions.setProgress(.failed(Self.goneFolderMessage(folder)), of: suggestion.id, in: sourceID)
            return
        }
        guard let runtime = runtimeSelections.selectedURL(for: harness) else {
            taskSuggestions.setProgress(.failed(L10n.format("%@ is not available in Yardlet.", harness.displayName)),
                                        of: suggestion.id, in: sourceID)
            return
        }
        taskSuggestions.setProgress(.starting, of: suggestion.id, in: sourceID)
        var connection = choice.connection
        var assignment: AccountAssignment?
        if taskSuggestions.choice(of: suggestion.id, in: sourceID) == nil,
           case let .success(start) = await assignAccount(
            harness: harness, model: Self.modelOption(choice.providerOptions, harness: harness), requested: nil) {
            connection = start.connection
            assignment = start.assignment
        }
        let submission = NewTaskDraft.Submission(
            originalText: TaskMessage.disarmed(suggestion.prompt), attachments: [], harness: harness, workspaceURL: place.folder,
            projectID: place.project?.id, runtimeURL: runtime, connection: connection, accountAssignment: assignment,
            startsInNewWorktree: place.folder != nil && place.startsInNewWorktree,
            providerOptions: choice.providerOptions,
            suggestion: NewTaskSuggestionOrigin(sourceTaskID: sourceID, suggestionID: suggestion.id,
                                                title: suggestion.title, prompt: suggestion.prompt,
                                                parentTaskID: parent.id == sourceID ? nil : parent.id),
            selectsTask: false, parentTaskID: parent.id, registersProject: choice.registersProject)
        let previousError = bootstrapError
        let failure: String?
        do {
            let created = try await createTask(submission)
            failure = created == nil
                ? (bootstrapError != previousError ? bootstrapError : nil) ?? L10n.string("The task could not start.")
                : nil
        } catch {
            failure = error.localizedDescription
        }
        taskSuggestions.setProgress(failure.map { .failed($0) }, of: suggestion.id, in: sourceID)
    }

    func doTaskSuggestionHere(_ suggestion: ConversationTaskSuggestion, in sourceID: UUID) async {
        guard let source = store.sessions.first(where: { $0.id == sourceID }),
              taskSuggestions.resolution(of: suggestion.id, in: sourceID) == nil,
              taskSuggestions.progress(of: suggestion.id, in: sourceID)?.isUnderWay != true else { return }
        taskSuggestions.setProgress(.sending, of: suggestion.id, in: sourceID)
        switch await deliverMessage(.request(TaskSuggestionHereMessage.text(for: suggestion)), to: source) {
        case .delivered, .steered, .queued, .afterStart, .afterReset, .afterAccountMove:
            taskSuggestions.markSentHere(suggestion.id, in: sourceID)
        case .undelivered:
            taskSuggestions.setProgress(.failed(L10n.string("The message could not be sent.")),
                                        of: suggestion.id, in: sourceID)
        }
    }

    func taskSuggestionOptions(_ suggestion: ConversationTaskSuggestion, from session: SessionRecord,
                               askForFolder: @escaping (@escaping (URL?) -> Void) -> Void) -> TaskSuggestionOptionsContext? {
        let source = store.sessions.first { $0.id == session.id } ?? session
        let start: SuggestedTaskStart
        switch suggestedTaskStart(for: suggestion, from: source) {
        case let .success(value): start = value
        case let .failure(failure):
            taskSuggestions.setProgress(.failed(failure.message), of: suggestion.id, in: source.id)
            return nil
        }
        noteGoneFolder(of: suggestedTaskChoice(for: suggestion, start: start, in: source.id), for: suggestion.id, in: source.id)
        let parent = start.parent
        let connections = connections, runtimes = runtimeSelections
        return TaskSuggestionOptionsContext(
            choice: { self.suggestedTaskChoice(for: suggestion, start: start, in: source.id) },
            parentLabel: parent.id == source.id ? nil : suggestedTaskPlaceLabel(for: suggestion, start: start, from: source),
            projects: projects.visibleGroups(sessions: store.sessions).compactMap(\.project),
            harnesses: runtimes.newTaskDescriptors,
            models: NewTaskModelSource(catalogs: modelCatalogs) {
                await self.refreshModelsIfStale(harness: $0, runtimeURL: $1, connection: $2, workspaceURL: $3)
            },
            accounts: { connections.choices(for: [$0]) },
            checkAccounts: { await connections.checkNewTaskAccounts(for: $0, runtimeSelections: runtimes) },
            runtimeURL: { runtimes.selectedURL(for: $0) },
            defaults: { self.suggestedTaskOptions(harness: $0, parent: parent) },
            connection: { self.suggestedTaskConnection(harness: $0, parent: parent) },
            isRepository: { RememberedFolders.shared.isInRepository($0) },
            asksForWorktree: suggestion.startsInNewWorktree,
            askForFolder: askForFolder,
            save: { choice in
                if let earlier = self.suggestedTaskChoice(for: suggestion, start: start, in: source.id).place.folder,
                   self.taskSuggestions.progress(of: suggestion.id, in: source.id) == .failed(Self.goneFolderMessage(earlier)) {
                    self.taskSuggestions.setProgress(nil, of: suggestion.id, in: source.id)
                }
                self.taskSuggestions.setChoice(choice, of: suggestion.id, in: source.id)
                self.noteGoneFolder(of: choice, for: suggestion.id, in: source.id)
            },
            start: { choice in
                self.taskSuggestions.setChoice(choice, of: suggestion.id, in: source.id)
                Task { await self.startTaskSuggestion(suggestion, from: source.id) }
            })
    }

    func taskMessageSenders(for session: SessionRecord) -> TaskMessageSenderLookup {
        TaskMessageSenderLookup(
            receiver: {
                let peer = self.taskMessagePeer(session.id)
                return .init(id: session.id, startedFromTaskID: peer.map(\.startedFromTaskID) ?? session.startedFromTaskID)
            },
            peer: { self.taskMessagePeer($0) })
    }

    private func taskMessagePeer(_ id: UUID) -> TaskMessageSender.Peer? {
        if let live = store.sessions.first(where: { $0.id == id }) {
            return .init(title: live.title, harness: live.harness, startedFromTaskID: live.startedFromTaskID)
        }
        return store.archivedOutline?[id].map {
            .init(title: $0.title, harness: $0.harness, startedFromTaskID: $0.startedFromTaskID)
        }
    }

    func taskSuggestionActions(for session: SessionRecord, askForFolder: @escaping (@escaping (URL?) -> Void) -> Void,
                               openTask: @escaping @MainActor (UUID) -> Void) -> TaskSuggestionActions {
        TaskSuggestionActions(
            resolution: { self.taskSuggestions.resolution(of: $0, in: session.id) },
            progress: { self.taskSuggestions.progress(of: $0, in: session.id) },
            start: { suggestion in Task { await self.startTaskSuggestion(suggestion, from: session.id) } },
            doHere: { suggestion in Task { await self.doTaskSuggestionHere(suggestion, in: session.id) } },
            optionsContext: { self.taskSuggestionOptions($0, from: session, askForFolder: askForFolder) },
            startPlace: { suggestion in
                let source = self.store.sessions.first { $0.id == session.id } ?? session
                guard case let .success(start) = self.suggestedTaskStart(for: suggestion, from: source) else {
                    return TaskSuggestionStartPlace(startsInWorktree: false)
                }
                let choice = self.suggestedTaskChoice(for: suggestion, start: start, in: source.id)
                return TaskSuggestionStartPlace(
                    label: self.suggestedTaskPlaceLabel(for: suggestion, start: start, choice: choice, from: source),
                    startsInWorktree: choice.place.folder != nil && choice.place.startsInNewWorktree,
                    settings: self.suggestedTaskSettingsLabel(choice, for: suggestion))
            },
            dismiss: { self.dismissTaskSuggestion($0, in: session.id) },
            openTask: openTask,
            canOpenTask: { id in self.store.sessions.contains { $0.id == id } }
        )
    }
}
