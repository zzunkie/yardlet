import Foundation
import YardletRemote

struct RemoteArchiveReading {
    static let longestReread = 10
    private static let mostRestarts = 3
    private(set) var rows: [RemoteArchivedTask] = []
    private(set) var cursor: String?
    private(set) var pages = 0
    private(set) var isWhole: Bool
    private var restarts = 0

    init(after cursor: String? = nil, pages: Int = 0) {
        self.cursor = cursor
        self.pages = cursor == nil ? 0 : pages
        isWhole = cursor == nil
    }

    @MainActor
    mutating func read(upTo wanted: Int, while goesOn: @MainActor () -> Bool,
                       ask: @MainActor (String?) async -> RemoteResponse) async -> RemoteError? {
        while true {
            let answer = await ask(cursor)
            if answer.error?.code == .invalidCursor, cursor != nil, restarts < Self.mostRestarts {
                (rows, cursor, pages, isWhole) = ([], nil, 0, true)
                restarts += 1
                continue
            }
            guard answer.ok else { return answer.error ?? RemoteError(.internal) }
            let page = answer.archivedTasks ?? [], ids = Set(page.map(\.task.id))
            rows = rows.filter { !ids.contains($0.task.id) } + page
            cursor = answer.cursor
            pages += 1
            guard cursor != nil, pages < (isWhole ? min(wanted, Self.longestReread) : wanted), goesOn() else { return nil }
        }
    }

    func unread(of held: [ArchivedSessionRecord], live: Set<String>) -> [ArchivedSessionRecord] {
        guard pages >= Self.longestReread, restarts == 0, let cursor,
              let last = held.firstIndex(where: { $0.id.uuidString == cursor }) else { return [] }
        let read = Set(rows.map(\.task.id))
        return held[(last + 1)...].filter { !read.contains($0.id.uuidString) && !live.contains($0.id.uuidString) }
    }
}

extension RemoteHostModel {
    func readTaskAccounts(_ taskID: String, refresh: Bool = false) async throws(RemoteError) -> [RemoteAccount] {
        let response = await responseToRead(.taskAccounts(taskID: taskID, refresh: refresh))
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

    func offerRename(_ session: SessionRecord) {
        renameTitle = untakenTitles[session.id] ?? session.title
        renameTask = session
    }

    func rename(_ session: SessionRecord, to title: String) {
        guard taskActions else { return }
        untakenTitles[session.id] = title
        let sent = RemoteRequest.taskAction(taskID: session.id.uuidString, action: .init(.rename, value: title))
        requestOnceBack(sent) { [weak self] response in
            guard let self else { return }
            if response.ok { self.tookTitle(title, of: session.id) } else { self.refuse(response.error, of: sent.taskID) }
        }
    }

    func tookTitle(_ title: String, of id: UUID) {
        if untakenTitles[id] == title { untakenTitles[id] = nil }
    }

    func forgetListedTitles() {
        guard !untakenTitles.isEmpty else { return }
        for task in tasks { tookTitle(task.title, of: RemoteSidebarMirror.sessionID(for: task.id)) }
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

    nonisolated static func mayChangeArchive(_ listed: Set<String>, from before: Set<String>,
                                             archived: [ArchivedSessionRecord]) -> Bool {
        let new = listed.subtracting(before)
        return !before.isSubset(of: listed) || archived.contains { new.contains($0.id.uuidString) }
    }

    func loadArchivedTasks(reset: Bool = true) async {
        guard taskActions else { return }
        guard !readingArchive else {
            if reset { dirtyArchive = true }
            return
        }
        readingArchive = true
        defer { readingArchive = false }
        let held = archivePages
        var reading: RemoteArchiveReading, refusal: RemoteError?
        repeat {
            reading = reset || dirtyArchive ? RemoteArchiveReading() : RemoteArchiveReading(after: archiveCursor, pages: held)
            dirtyArchive = false
            refusal = await reading.read(upTo: max(1, held + (reset ? 0 : 1)), while: { !self.dirtyArchive }) {
                await self.responseToRead(.archivedTasks(cursor: $0))
            }
        } while dirtyArchive && isConnected
        if let refusal { commandError = Self.message(for: refusal, host: name); return }
        take(reading, pagesBefore: held)
    }

    private func take(_ reading: RemoteArchiveReading, pagesBefore held: Int) {
        var names: [UUID: String] = [:]
        let rows = reading.rows.compactMap { archived -> ArchivedSessionRecord? in
            guard let id = UUID(uuidString: archived.task.id) else { return nil }
            names[id] = archived.projectName
            let mirror = RemoteSidebarMirror(hostID: host.id, projects: projects, tasks: [archived.task])
            guard let session = mirror.sessions.first(where: { $0.id == id }) else { return nil }
            return ArchivedSessionRecord(session: session,
                archivedAt: Date(timeIntervalSince1970: Double(archived.archivedAt) / 1000), isProviderArchived: false)
        }
        let before = archivedTasks ?? [], fresh = Set(rows.map(\.id))
        let rest = reading.isWhole ? reading.unread(of: before, live: Set(tasks.map(\.id))) : []
        let earlier = reading.isWhole ? [] : before.filter { !fresh.contains($0.id) }
        for record in rest + earlier { names[record.id] = archiveProjectNames[record.id] }
        if archiveProjectNames != names { archiveProjectNames = names }
        let next = earlier + rows + rest
        if archivedTasks != next { archivedTasks = next }
        archiveCursor = rest.last.map(\.id.uuidString) ?? reading.cursor
        archivePages = rest.isEmpty ? reading.pages : held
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
        }
        await loadArchivedTasks()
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
