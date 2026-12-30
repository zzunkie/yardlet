import Foundation
import YardletRemote

extension RemoteHostModel {
    func readTaskAccounts(_ taskID: String, refresh: Bool = false) async throws(RemoteError) -> [RemoteAccount] {
        let response = await response(to: .taskAccounts(taskID: taskID, refresh: refresh))
        guard response.ok, let accounts = response.taskAccounts else { throw response.error ?? RemoteError(.unavailable) }
        return accounts
    }

    func chooseTaskAccount(_ accountID: String, taskID: String) async -> Bool {
        await perform(.taskAction(taskID: taskID, action: .init(.chooseAccount, value: accountID)))
    }

    func taskAction(_ session: SessionRecord, _ action: RemoteTaskAction) {
        guard taskActions else { return }
        send(.taskAction(taskID: session.id.uuidString, action: action))
    }

    func openOriginalConversation(of session: SessionRecord) async {
        if let id = await originalConversation(of: session) { select(.task(id)) }
    }

    func originalConversation(of session: SessionRecord) async -> String? {
        let answer = await response(to: .openOriginalConversation(taskID: session.id.uuidString))
        guard answer.ok, let id = answer.taskId else {
            commandError = Self.message(for: answer.error, host: name)
            return nil
        }
        return id
    }

    func projectMoveOptions(_ session: SessionRecord) -> TaskProjectMove.Options {
        return .init(destinations: sidebar.projects.filter { $0.id != session.projectID },
                     removableFrom: tasks.first { $0.id == session.id.uuidString }?.canReturnToChats == true
                        ? sidebar.projects.first { $0.id == session.projectID } : nil)
    }

    func loadArchivedTasks(reset: Bool = true) async {
        guard taskActions else { return }
        guard !readingArchive else {
            if reset { dirtyArchive = true }
            return
        }
        readingArchive = true
        defer { readingArchive = false }
        var reset = reset
        var answer: RemoteResponse
        repeat {
            if dirtyArchive { reset = true }
            dirtyArchive = false
            answer = await response(to: .archivedTasks(cursor: reset ? nil : archiveCursor))
            if !answer.ok, answer.error?.code == .invalidCursor, !reset { dirtyArchive = true }
        } while dirtyArchive && isConnected
        guard answer.ok else { commandError = Self.message(for: answer.error, host: name); return }
        if reset { archiveProjectNames = [:] }
        let rows = (answer.archivedTasks ?? []).compactMap { archived -> ArchivedSessionRecord? in
            guard let id = UUID(uuidString: archived.task.id) else { return nil }
            archiveProjectNames[id] = archived.projectName
            let mirror = RemoteSidebarMirror(hostID: host.id, projects: projects, tasks: [archived.task])
            guard let session = mirror.sessions.first(where: { $0.id == id }) else { return nil }
            return ArchivedSessionRecord(session: session,
                archivedAt: Date(timeIntervalSince1970: Double(archived.archivedAt) / 1000), isProviderArchived: false)
        }
        archivedTasks = reset ? rows : (archivedTasks ?? []) + rows
        archiveCursor = answer.cursor
    }

    func loadArchivedTasks(upTo pages: Int, while isMissing: @MainActor () -> Bool) async {
        for _ in 0..<pages {
            guard let cursor = archiveCursor, isMissing() else { return }
            await loadArchivedTasks(reset: false)
            guard archiveCursor != cursor else { return }
        }
    }

    func restoreTask(_ record: ArchivedSessionRecord) async {
        restoringArchived.insert(record.id)
        defer { restoringArchived.remove(record.id) }
        if await perform(.taskAction(taskID: record.id.uuidString, action: .init(.unarchive))) {
            archivedTasks?.removeAll { $0.id == record.id }
            await loadArchivedTasks()
        }
    }

    func suggestionAnswered(_ id: String, in taskID: String) {
        conversations[taskID]?.pressed(suggestion: id)
        readKeptAgain(taskID)
    }

    func taskMessageSenders(in conversation: RemoteConversationModel) -> TaskMessageSenderLookup {
        let taskID = conversation.taskID
        return TaskMessageSenderLookup(
            receiver: {
                .init(id: UUID(uuidString: taskID), startedFromTaskID: self.taskMessagePeer(taskID)?.startedFromTaskID,
                      device: self.name)
            },
            peer: { self.taskMessagePeer($0.uuidString) })
    }

    private func taskMessagePeer(_ id: String) -> TaskMessageSender.Peer? {
        if let live = task(id) {
            return .init(title: live.title, harness: HarnessKind(rawValue: live.harness),
                         startedFromTaskID: live.parentTaskId.flatMap(UUID.init(uuidString:)))
        }
        return archivedTasks?.first { $0.id.uuidString == id }.map {
            .init(title: $0.session.title, harness: $0.session.harness, startedFromTaskID: $0.session.startedFromTaskID)
        }
    }

    func suggestionActions(in conversation: RemoteConversationModel,
                           openTask: @escaping @MainActor (UUID) -> Void) -> TaskSuggestionActions {
        let taskID = conversation.taskID
        func key(_ id: String) -> String { "suggestion \(taskID) \(id)" }
        func mark(_ id: String) -> String { conversation.suggestions[id]?.suggestionState ?? "" }
        func act(_ id: String, _ action: RemoteSuggestionAction) {
            asks.ask(key(id), mark: mark(id)) { [weak self] in
                let isTaken = await self?.perform(.actOnSuggestion(taskID: taskID, suggestionID: id, action: action)) == true
                self?.suggestionAnswered(id, in: taskID)
                return isTaken
            }
        }
        let offersOptions = offersSuggestionOptions
        return TaskSuggestionActions(
            resolution: { conversation.suggestions[$0].flatMap(RemoteSuggestionState.resolution) },
            progress: { id in
                self.asks.waits(key(id), mark: mark(id)) ? .sending
                    : conversation.suggestions[id].flatMap { RemoteSuggestionState.progress($0, host: self.name) } },
            start: { act($0.id, .start) },
            doHere: { act($0.id, .here) },
            optionsContext: { suggestion in
                guard offersOptions else { return nil }
                let options = RemoteSuggestionOptions(host: self, taskID: taskID, suggestion: suggestion)
                Task { await options.read() }
                return options
            },
            optionsUnavailable: offersOptions ? nil : L10n.format("It starts with the choices set on %@.", name),
            dismiss: { act($0, .dismiss) },
            openTask: openTask,
            canOpenTask: { self.task($0.uuidString) != nil })
    }
}
