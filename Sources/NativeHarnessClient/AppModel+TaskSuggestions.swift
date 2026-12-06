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
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else {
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
        let draft = composerDrafts.home
        let place = SuggestedTaskPlace.of(suggestion, from: parent, in: projects.projects,
                                          worktreeByDefault: { draft.startsInNewWorktree(projectID: $0) })
        if let folder = place.folder, suggestion.cwd != nil {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.nativePath, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                return .failure(SuggestedTaskStartFailure(message:
                    L10n.format("The folder %@ is no longer there.", ProjectSidebarPresentation.displayPath(for: folder))))
            }
        }
        return .success(SuggestedTaskStart(parent: parent, place: place))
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
        let local = suggestion.startsInNewWorktree && choice.place.folder.map { !SuggestedTaskPlace.isInRepository($0) } == true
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
        let message = TaskSuggestionHereMessage.text(for: suggestion)
        switch await deliverMessage(to: source, text: { _ in message }) {
        case .delivered, .steered, .queued, .afterStart, .afterReset, .afterAccountMove:
            taskSuggestions.markSentHere(suggestion.id, in: sourceID)
        case .undelivered:
            taskSuggestions.setProgress(.failed(L10n.string("The message could not be sent.")),
                                        of: suggestion.id, in: sourceID)
        }
    }
}
