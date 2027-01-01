import Foundation
import YardletAgentTools

struct SessionToolCaller: Equatable {
    let id: UUID
    let hostTaskID: UUID
    let harness: HarnessKind
    let workspaceURL: URL
    let roots: [URL]
    let projectID: UUID?
    let title: String
    let agentDepth: Int
    let permission: TaskPermissionLevel
    let deadline: ContinuousClock.Instant
    var externalClient: String?
    var allowedReadTaskIDs: Set<UUID>? = nil

    var senderID: String {
        externalClient.map(ExternalAgentToolCatalog.session(for:)) ?? hostTaskID.uuidString
    }

    var remaining: Duration {
        max(.zero, deadline - ContinuousClock.now)
    }
}

enum SessionToolStart {
    case agent
    case task(under: UUID?)
}

enum TaskMessageDelivery: Equatable {
    case delivered
    case steered
    case queued
    case afterStart
    case afterReset(Date)
    case afterAccountMove
    case undelivered(String)
}

extension AppModel: SessionToolHandling, AgentToolApprovalHandling {
    func callSessionTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
        let arguments = JSONValue(arguments)
        guard let caller = sessionToolCaller(callerID) else {
            return .error("Yardlet no longer has the task that made this call.")
        }
        switch name {
        case SessionToolCatalog.listTasks: return await listTasks(arguments, caller: caller)
        case SessionToolCatalog.readTask: return await readTask(arguments, caller: caller)
        case SessionToolCatalog.sendMessageToTask: return await sendMessageToTask(arguments, caller: caller)
        case SessionToolCatalog.waitTasks: return await waitTasks(arguments, caller: caller)
        case SessionToolCatalog.createTask: return await createChildTask(arguments, caller: caller)
        case SessionToolCatalog.runAgent: return await runAgent(arguments, caller: caller)
        case SessionToolCatalog.archiveTask: return await archiveTasks(arguments, caller: caller)
        case SessionToolCatalog.listProjects: return listProjects(caller: caller)
        case SessionToolCatalog.createProject: return await createProject(arguments, caller: caller)
        case SessionToolCatalog.hideProject: return await hideProject(arguments, caller: caller)
        case SessionToolCatalog.showProject: return await showProject(arguments, caller: caller)
        case SessionToolCatalog.listAccounts: return await listAccounts(arguments, caller: caller)
        case SessionToolCatalog.listPersonalAgents, SessionToolCatalog.readPersonalAgent,
             SessionToolCatalog.readPersonalAgentThread:
            return await callPersonalAgentTool(named: name, arguments: arguments)
        case TerminalToolCatalog.readTerminal: return readTerminal(arguments, caller: caller)
        case SettingsToolCatalog.list: return listSettings(caller: caller)
        case SettingsToolCatalog.update: return await updateSetting(arguments, caller: caller)
        default: return .error("Unknown tool: \(name)")
        }
    }

    func sessionToolCaller(_ id: UUID) -> SessionToolCaller? {
        if let session = store.sessions.first(where: { $0.id == id }) {
            return SessionToolCaller(
                id: id, hostTaskID: id, harness: session.harness, workspaceURL: session.workspaceURL,
                roots: [session.workspaceURL] + session.additionalRootURLs,
                projectID: project(for: session)?.id, title: session.title,
                agentDepth: 0, permission: sessionToolPermission(of: session),
                deadline: (ApprovalWait.callStarted ?? .now) + sessionToolWaitCeiling(for: session.harness))
        }
        if let run = sessionTools.run(id), let host = store.sessions.first(where: { $0.id == run.hostTaskID }) {
            return SessionToolCaller(
                id: id, hostTaskID: host.id, harness: run.harness, workspaceURL: run.workspaceURL,
                roots: [run.workspaceURL], projectID: project(for: host)?.id, title: host.title,
                agentDepth: run.depth, permission: run.permission,
                deadline: (ApprovalWait.callStarted ?? .now) + sessionToolWaitCeiling(for: run.harness))
        }
        return nil
    }

    func agentToolHarnessProcesses(for callerID: UUID) -> Set<Int32>? {
        let harness: HarnessKind
        if let session = store.sessions.first(where: { $0.id == callerID }) {
            harness = session.harness
        } else if let run = sessionTools.run(callerID) {
            harness = run.harness
        } else {
            return nil
        }
        let registered = TaskProcessRegistry.shared.registered
        switch HarnessCatalog.descriptor(for: harness)?.transport {
        case .claudeStreamJSON?:
            return Set(registered.filter { $0.value == .task(callerID) }.keys)
        case .codexAppServer?:
            return Set(registered.filter { if case .codexAppServer = $0.value { true } else { false } }.keys)
        default:
            return [ProcessInfo.processInfo.processIdentifier]
        }
    }

    func sessionToolDepth(of taskID: UUID) -> Int {
        let parents = Dictionary(store.sessions.map { ($0.id, $0.parentTaskID) }, uniquingKeysWith: { first, _ in first })
        var depth = 0
        var seen: Set<UUID> = [taskID]
        var next = parents[taskID] ?? nil
        while let id = next, seen.insert(id).inserted {
            if let listed = parents[id] {
                depth += 1
                next = listed
            } else {
                next = store.archivedParentIDs[id]
            }
        }
        return depth
    }

    func sessionToolPermission(of session: SessionRecord) -> TaskPermissionLevel {
        TaskPermissionLevel.level(of: session)
    }

    func listTasks(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        let scope = arguments["scope"]?.stringValue ?? "project"
        guard scope == "project" || scope == "all" else { return .error("scope must be \"project\" or \"all\".") }
        let limit = Self.integer(arguments["limit"]).map { min(max($0, 1), SessionToolPolicy.listMaximumLimit) }
            ?? SessionToolPolicy.listDefaultLimit
        var states: Set<String>?
        if let value = arguments["state"] {
            let words: [String?] = switch value {
            case let .array(values): values.map(\.stringValue)
            default: [value.stringValue]
            }
            let known: Set<String> = ["waiting", "unread", "active", "idle", "archived"]
            guard !words.isEmpty, words.allSatisfy({ $0.map(known.contains) == true }) else {
                return .error("state must be waiting, unread, active, idle or archived, or a list of them.")
            }
            states = Set(words.compactMap { $0 })
        }
        let includeArchived = Self.bool(arguments["include_archived"]) == true || states?.contains("archived") == true
        var olderThan: Date?
        if let value = arguments["older_than"] {
            guard let date = value.stringValue.flatMap(Self.listDate) else {
                return .error("older_than must be an ISO 8601 date or date-time, such as 2026-10-04 or 2026-10-04T09:00:00Z.")
            }
            olderThan = date
        }
        if includeArchived, store.archivedSessions == nil {
            try? await store.loadArchivedSessions()
        }
        func matches() -> [(session: SessionRecord, entry: SessionToolText.TaskEntry)] {
            let neighbors = splitWindows.neighbors(of: caller.hostTaskID)
            let onScreen = sessionToolOnScreenIDs()
            var listed: [(session: SessionRecord, archived: Bool)] = sidebarSessions.map { ($0, false) }
            if let host = store.sessions.first(where: { $0.id == caller.hostTaskID }),
               !listed.contains(where: { $0.session.id == host.id }) {
                listed.append((host, false))
            }
            if includeArchived {
                let activeIDs = Set(listed.map(\.session.id))
                for record in store.archivedSessions ?? [] where !activeIDs.contains(record.id) {
                    let taskProject = project(for: record.session)
                    if taskProject?.isHidden == true,
                       !(caller.projectID != nil && taskProject?.id == caller.projectID) { continue }
                    listed.append((record.session, true))
                }
            }
            return listed.filter { item in
                let session = item.session
                let lastActivity = item.archived
                    ? session.updatedAt
                    : max(session.updatedAt, providerActivityBySessionID[session.id] ?? .distantPast)
                return (scope == "all" || (!item.archived && (session.id == caller.hostTaskID || neighbors.contains(session.id)))
                    || (caller.projectID != nil && project(for: session)?.id == caller.projectID))
                    && olderThan.map { lastActivity < $0 } != false
            }.map { item in
                let session = item.session
                return (session, SessionToolText.entry(
                    session, projectName: project(for: session)?.name,
                    detail: item.archived ? nil : taskAttentionDetails[session.id],
                    isShellBusy: !item.archived && shellBusySessionIDs.contains(session.id),
                    isSelf: !item.archived && session.id == caller.hostTaskID,
                    inSameSplit: !item.archived && session.id != caller.hostTaskID && neighbors.contains(session.id),
                    onScreen: !item.archived && onScreen.contains(session.id),
                    lastActivity: item.archived ? nil : providerActivityBySessionID[session.id],
                    archived: item.archived))
            }.filter { states?.contains($0.entry.state) != false }
        }
        let outside = matches().map(\.session).filter { sessionToolReadsPastProject($0, caller: caller) }
        if !outside.isEmpty, sessionToolAsksPerson(caller) {
            let names = outside.reduce(into: [String]()) { names, task in
                let name = projects.displayName(for: task)
                if !names.contains(name) { names.append(name) }
            }
            let allowed = await askPerson(title: L10n.string("List every project's tasks"),
                                          detail: L10n.format("%@ → %@", caller.title, names.joined(separator: ", ")),
                                          caller: caller)
            guard allowed else {
                return .failure("Not listed: the person did not approve listing other projects' tasks. "
                    + "scope \"project\" lists this project's.", .refused, retry: .withChanges)
            }
        }
        let entries = matches().map(\.entry)
        guard let page = SessionToolText.page(entries, limit: limit, cursor: arguments["cursor"]?.stringValue) else {
            return .error("That cursor is not from list_tasks. List again without cursor.")
        }
        let listing = SessionToolText.Listing(
            scope: scope,
            project: projects.project(id: caller.projectID)?.name,
            tasks: page.tasks,
            total: page.total,
            nextCursor: page.cursor,
            note: SessionToolText.untrustedNote)
        return .text(SessionToolText.json(listing))
    }

    static func listDate(_ text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let date = try? Date(text, strategy: .iso8601) { return date }
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
        let day = DateFormatter()
        day.calendar = Calendar(identifier: .gregorian)
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = .current
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: text)
    }

    func sessionToolOnScreenIDs() -> Set<UUID> {
        var ids = Set(splitWindows.onScreenSessionIDs)
        if let selected = store.selectedSessionID { ids.insert(selected) }
        return ids
    }

    func readTask(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        guard let reference = arguments["task_id"]?.stringValue?.trimmingCharacters(in: .whitespaces),
              !reference.isEmpty else { return .error("task_id is required.") }
        let archiveRequest: SessionToolArchive.Request?
        switch SessionToolArchive.parse(arguments, isExternalClient: caller.externalClient != nil) {
        case let .success(parsed): archiveRequest = parsed
        case let .failure(error): return error.result("Not read")
        }
        if let run = await agentRunForRead(reference, caller: caller) {
            if archiveRequest != nil {
                return .failure("Not read: archive search and around_position are for Yardlet tasks, not run_agent subagents.",
                                .invalidArguments, retry: .withChanges)
            }
            return await readAgentRun(run, arguments: arguments, caller: caller)
        }
        let resolved: ResolvedReadTask
        switch await sessionToolTaskForRead(reference, caller: caller) {
        case let .success(found): resolved = found
        case let .failure(error): return error.result("Not read")
        }
        var session = resolved.session
        if let reason = await sessionToolReadApproval(of: [session], caller: caller) {
            return .failure("Not read: \(reason)", .refused, retry: .no)
        }
        if let archiveRequest {
            return await readTaskArchive(resolved, request: archiveRequest, caller: caller)
        }
        let id = session.id
        let turns = Self.integer(arguments["turns"]) ?? SessionToolPolicy.readDefaultTurns
        let cursor = arguments["cursor"]?.stringValue
        let conversationResult: SessionToolText.Conversation?
        let emptyBody: String
        let archivedRecord: ArchivedSessionRecord?
        switch resolved {
        case .active:
            archivedRecord = nil
            if transcriptBySessionID[session.id]?.isEmpty != false, codexPresentationBySessionID[session.id] == nil {
                await refreshConversationStatus(for: session)
                session = store.sessions.first(where: { $0.id == id }) ?? session
            }
            conversationResult = sessionToolConversation(of: session, turns: turns, cursor: cursor)
            emptyBody = "(No conversation yet.)"
        case let .archived(record):
            archivedRecord = record
            let reading = await readArchivedTaskForSessionTool(record, turns: turns, cursor: cursor)
            conversationResult = sessionToolConversation(of: reading, turns: turns, cursor: cursor)
            emptyBody = switch reading.outcome {
            case .unsupported:
                "(Archived \(session.harness.displayName) conversations cannot be read without unarchiving.)"
            case .unavailable:
                "(No saved conversation could be read from \(session.harness.displayName)'s history.)"
            case .reading, .shown:
                "(No conversation yet.)"
            }
        }
        guard let conversation = conversationResult else {
            let what = cursor?.hasPrefix(SessionToolText.listCursorPrefix) == true ? "is list_tasks' cursor, not read_task's"
                : "names no turn of this task: it is another task's, or its turn is no longer loaded"
            return .failure("Not read: that cursor \(what). Read task \(session.id.uuidString) again without cursor.",
                            .invalidArguments, retry: .withChanges)
        }
        let isArchived = archivedRecord != nil
        var head = readTaskDetailsJSON(for: session, archivedRecord: archivedRecord, caller: caller)
        head += "\n\nShowing \(conversation.shownTurns) of \(conversation.totalTurns) loaded turns."
        if let next = conversation.cursor { head += " Pass cursor \"\(next)\" for earlier turns." }
        head += " " + SessionToolText.untrustedNote
        let body = conversation.text.isEmpty ? emptyBody : conversation.text
        if !isArchived, cursor == nil, conversation.shownTurns > 0 { await sessionToolNoteParentRead(of: id, by: caller) }
        return .text(head + "\n\n" + body)
    }

    func readTaskDetailsJSON(
        for session: SessionRecord,
        archivedRecord: ArchivedSessionRecord?,
        caller: SessionToolCaller
    ) -> String {
        let isArchived = archivedRecord != nil
        let neighbors = splitWindows.neighbors(of: caller.hostTaskID)
        var details = SessionToolText.entry(
            session, projectName: project(for: session)?.name,
            detail: isArchived ? nil : taskAttentionDetails[session.id],
            isShellBusy: !isArchived && shellBusySessionIDs.contains(session.id),
            isSelf: !isArchived && session.id == caller.hostTaskID,
            inSameSplit: !isArchived && session.id != caller.hostTaskID && neighbors.contains(session.id),
            onScreen: !isArchived && sessionToolOnScreenIDs().contains(session.id),
            lastActivity: isArchived ? nil : providerActivityBySessionID[session.id],
            archived: isArchived)
        if details.title.isEmpty { details.title = session.title }
        let children = store.sessions.filter { $0.parentTaskID == session.id }.map(\.id.uuidString)
        let servers = isArchived ? [] : resourceMonitor.servers(of: session.id).map {
            ReadTaskDetails.Server(url: $0.url.absoluteString, process: $0.processName)
        }
        let hosted = isArchived ? [] : sessionTools.runs(hostedBy: session.id).filter { !$0.state.isFinished }
        let subagents = hosted.map { run in
            let asks = run.pendingRequests.map(\.title)
            return ReadTaskDetails.Subagent(agentId: run.id.uuidString, harness: run.harness.rawValue,
                                            state: run.state.word, asks: asks.isEmpty ? nil : asks)
        }
        return SessionToolText.json(ReadTaskDetails(
            task: details, folder: session.workspaceURL.nativePath,
            createdAt: SessionToolText.iso(session.createdAt),
            archivedAt: archivedRecord?.archivedAt.map(SessionToolText.iso),
            childTaskIds: children.isEmpty ? nil : children,
            queuedMessages: isArchived ? 0 : followUps.queue(for: session.id).count,
            servers: servers.isEmpty ? nil : servers,
            subagents: subagents.isEmpty ? nil : subagents,
            account: accountAssignments.assignment(for: session.id)?.toolLine))
    }

    private struct ReadAgentRun {
        var details: ReadAgentRunDetails
        var hostTaskID: UUID
        var workspaceURL: URL
        var presentation: ConversationPresentation?
    }

    private struct ReadAgentRunDetails: Encodable {
        var agentId: String
        var taskId: String
        var harness: String
        var model: String?
        var state: String
        var folder: String
        var startedAt: String
        var asks: [String]?
    }

    private func agentRunForRead(_ reference: String, caller: SessionToolCaller) async -> ReadAgentRun? {
        guard caller.externalClient == nil, let id = UUID(uuidString: reference),
              !store.sessions.contains(where: { $0.id == id }) else { return nil }
        let run = sessionTools.run(id)
        let host = run?.hostTaskID ?? caller.hostTaskID
        if let run, !run.hasLetGoOfTranscript {
            let asks = run.pendingRequests.map(\.title)
            return ReadAgentRun(
                details: ReadAgentRunDetails(
                    agentId: id.uuidString, taskId: host.uuidString, harness: run.harness.rawValue, model: run.model,
                    state: run.state.word, folder: run.workspaceURL.nativePath,
                    startedAt: SessionToolText.iso(run.startedAt), asks: asks.isEmpty ? nil : asks),
                hostTaskID: host, workspaceURL: run.workspaceURL, presentation: run.presentation())
        }
        guard let kept = await sessionTools.readKeptRun(id, hostTaskID: host) else { return nil }
        let folder = URL(filePath: kept.workspacePath, directoryHint: .isDirectory)
        let presentation = await Task.detached(priority: .userInitiated) { kept.presentation() }.value
        return ReadAgentRun(
            details: ReadAgentRunDetails(
                agentId: id.uuidString, taskId: host.uuidString, harness: kept.harness, model: kept.model,
                state: run?.state.word ?? kept.state, folder: folder.nativePath,
                startedAt: SessionToolText.iso(kept.startedAt)),
            hostTaskID: host, workspaceURL: folder, presentation: presentation)
    }

    private func readAgentRun(_ run: ReadAgentRun, arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        guard let host = store.sessions.first(where: { $0.id == run.hostTaskID }) else {
            return .failure("Not read: the task that runs \(run.details.agentId) is gone.", .refused, retry: .no)
        }
        if let reason = await sessionToolReadApproval(of: [host], caller: caller) {
            return .failure("Not read: \(reason)", .refused, retry: .no)
        }
        var head = SessionToolText.json(run.details)
        guard let presentation = run.presentation, !presentation.turns.isEmpty else {
            return .text(head + "\n\n(No conversation yet.)")
        }
        guard let conversation = SessionToolText.longConversation(
            presentation, workspaceURL: run.workspaceURL,
            turns: Self.integer(arguments["turns"]) ?? SessionToolPolicy.readDefaultTurns,
            cursor: arguments["cursor"]?.stringValue) else {
            return .failure("Not read: that cursor names no turn of this subagent. Read \(run.details.agentId) again "
                + "without cursor.", .invalidArguments, retry: .withChanges)
        }
        head += "\n\nShowing \(conversation.shownTurns) of \(conversation.totalTurns) turns."
        if let next = conversation.cursor { head += " Pass cursor \"\(next)\" for what came before." }
        return .text(head + " " + SessionToolText.untrustedNote + "\n\n" + conversation.text)
    }

    private struct ReadTaskDetails: Encodable {
        var task: SessionToolText.TaskEntry
        var folder: String
        var createdAt: String
        var archivedAt: String?
        var childTaskIds: [String]?
        var queuedMessages: Int
        var servers: [Server]?
        var subagents: [Subagent]?
        var account: String?

        struct Server: Encodable {
            var url: String
            var process: String
        }

        struct Subagent: Encodable {
            var agentId: String
            var harness: String
            var state: String
            var asks: [String]?
        }
    }

    func readArchivedTaskForSessionTool(_ record: ArchivedSessionRecord, turns: Int,
                                        cursor: String?) async -> ArchivedTaskReading {
        let reading = ArchivedTaskReading(record: record)
        await readArchivedConversation(reading)
        let wanted = max(1, min(turns, SessionToolPolicy.readMaximumTurns))
        let maxEarlierPages = 8
        var pages = 0
        while reading.hasEarlierHistory, pages < maxEarlierPages {
            let ids = sessionToolTurnIDs(of: reading)
            let needsMore: Bool
            if let cursor {
                guard cursor.hasPrefix(SessionToolText.cursorPrefix) else { break }
                if let shown = SessionToolText.shownTurns(ids: ids, turns: wanted, cursor: cursor) {
                    needsMore = shown.lowerBound == 0
                } else {
                    needsMore = true
                }
            } else {
                needsMore = ids.count <= wanted
            }
            guard needsMore else { break }
            await readEarlierArchivedHistory(reading)
            pages += 1
            if sessionToolTurnIDs(of: reading).count <= ids.count { break }
        }
        return reading
    }

    private func sessionToolTurnIDs(of reading: ArchivedTaskReading) -> [String] {
        sessionToolPresentation(
            for: reading.session, codexState: reading.codexState, transcript: reading.transcript,
            status: .ready, reading: { _ in 0..<0 }
        ).turns.map(\.id)
    }

    private func sessionToolConversation(of reading: ArchivedTaskReading, turns: Int, cursor: String?) -> SessionToolText.Conversation? {
        let presentation = sessionToolPresentation(
            for: reading.session, codexState: reading.codexState, transcript: reading.transcript, status: .ready
        ) { ids in
            SessionToolText.shownTurns(ids: ids, turns: turns, cursor: cursor) ?? 0..<0
        }
        return SessionToolText.conversation(presentation, workspaceURL: reading.session.workspaceURL, turns: turns, cursor: cursor)
    }

    func sessionToolConversation(of session: SessionRecord, turns: Int, cursor: String?) -> SessionToolText.Conversation? {
        let presentation = sessionToolPresentation(of: session) { ids in
            SessionToolText.shownTurns(ids: ids, turns: turns, cursor: cursor) ?? 0..<0
        }
        return SessionToolText.conversation(presentation, workspaceURL: session.workspaceURL, turns: turns, cursor: cursor)
    }

    func sessionToolPresentation(of session: SessionRecord,
                                 reading: ([String]) -> Range<Int> = { $0.indices }) -> ConversationPresentation {
        sessionToolPresentation(
            for: session, codexState: codexPresentationBySessionID[session.id],
            transcript: TranscriptTurns(transcriptBySessionID[session.id] ?? []), status: session.status,
            reading: reading)
    }

    private func sessionToolPresentation(
        for session: SessionRecord,
        codexState: CodexTaskState?,
        transcript: TranscriptTurns,
        status: SessionStatus,
        reading: ([String]) -> Range<Int>
    ) -> ConversationPresentation {
        func project(ids: [String], _ turn: (Int) -> ConversationTurn) -> [ConversationTurn] {
            let read = reading(ids).clamped(to: ids.indices)
            return ids.indices.map { index in
                read.contains(index) ? turn(index)
                    : ConversationTurn(id: ids[index], status: .unknown(nil), timing: ConversationTurnTiming())
            }
        }
        if HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline,
           let state = codexState, state.thread?.turns.isEmpty == false {
            let others = ChainedConversationTurns.others(of: transcript, chain: session.sessionChain, codex: state)
            return CodexConversationProjection.presentation(state, workspaceURL: session.workspaceURL,
                                                            historySelection: nil) { inputs in
                if let others {
                    return ChainedConversation.turns(of: others, beside: inputs, hasEarlier: state.thread?.turnsNextCursor != nil,
                                                     reading: reading)
                }
                return project(ids: (0..<inputs.count).map(inputs.id(at:))) { CodexConversationProjection.turn(inputs.input(at: $0)) }
            }
        }
        var requests = TranscriptRequestIndex()
        return TranscriptConversationProjection.presentation(
            from: transcript, harness: session.harness,
            status: status, latestTurnIsComplete: session.completionState == .completed,
            latestTurnWasCutOff: session.completionState == .interrupted, requests: &requests) { inputs in
            project(ids: (0..<inputs.count).map { inputs.id(at: $0).uuidString }) {
                TranscriptConversationProjection.turn(inputs.input(at: $0))
            }
        }
    }

    func conversationTurns(of session: SessionRecord) -> LazyMapCollection<Range<Int>, ConversationTurn> {
        if HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline,
           let state = codexPresentationBySessionID[session.id], let thread = state.thread, !thread.turns.isEmpty {
            let inputs = CodexConversationProjection.turnInputs(state, thread: thread, workspaceURL: session.workspaceURL,
                                                                historySelection: nil)
            return (0..<inputs.count).lazy.map { CodexConversationProjection.turn(inputs.input(at: $0)) }
        }
        var requests = TranscriptRequestIndex()
        let inputs = TranscriptConversationProjection.turnInputs(
            transcript(for: session.id), harness: session.harness, status: session.status,
            latestTurnIsComplete: session.completionState == .completed,
            latestTurnWasCutOff: session.completionState == .interrupted, requests: &requests)
        return (0..<inputs.count).lazy.map { TranscriptConversationProjection.turn(inputs.input(at: $0)) }
    }

    func sendMessageToTask(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        sessionTools.clearReported(from: caller.id)
        guard let reference = arguments["task_id"]?.stringValue?.trimmingCharacters(in: .whitespaces),
              !reference.isEmpty else { return .error("Not sent: task_id is required.") }
        let message = (arguments["message"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return .error("Not sent: message is required.") }
        guard message.count <= SessionToolCatalog.maximumMessageLength else {
            return .error("Not sent: the message is longer than \(SessionToolCatalog.maximumMessageLength) characters.")
        }
        guard !message.hasPrefix("/") else {
            return .error("Not sent: slash commands are not sent to other tasks. Send the request in words instead.")
        }
        if let id = UUID(uuidString: reference), let run = sessionTools.run(id) {
            return await sendMessageToAgentRun(run, message: message, arguments: arguments, caller: caller)
        }
        if let id = UUID(uuidString: reference), !store.sessions.contains(where: { $0.id == id }),
           let kept = sessionTools.keptRun(id, hostTaskID: caller.hostTaskID) {
            return .failure("Not sent: \(Self.closedAgentRunRefusal(id, state: kept.state))", .refused, retry: .no)
        }
        let target: SessionRecord
        switch await sessionToolTask(reference, caller: caller) {
        case let .success(found): target = found
        case let .failure(error): return error.result("Not sent")
        }
        guard target.id != caller.hostTaskID else {
            return .failure("Not sent: that is this task.", .invalidArguments, retry: .withChanges)
        }
        let quoted: PersonQuotes
        switch personQuotes(arguments, caller: caller) {
        case let .success(found): quoted = found
        case let .failure(error): return error.result("Not sent")
        }
        if let reason = await sessionToolMessageApproval(to: target, message: message, caller: caller) {
            return .failure("Not sent: \(reason)", .refused, retry: .no)
        }
        let sender = TaskMessage(senderID: caller.senderID, senderName: caller.title, body: message,
                                 quotes: quoted.quotes)
        let title = target.title.isEmpty ? "" : " (\(target.title))"
        let priorTurnID = latestTurnID(of: target)
        let callerSession = store.sessions.first(where: { $0.id == caller.id })
        let explicitNotify = Self.bool(arguments["notify"])
        let shouldNotify = explicitNotify ?? (target.parentTaskID == caller.hostTaskID)
        let delivery = await deliverTaskMessage(sender, to: target)
        if case .undelivered = delivery {
        } else {
            let isParent = callerSession?.parentTaskID == target.id
            let reachedImmediately = delivery == .delivered || delivery == .steered
            sessionTools.noteReported(from: caller.id, to: target.id, isParent: isParent,
                                      reachedImmediately: reachedImmediately)
            if shouldNotify {
                let requiresTurnAdvance = delivery != .steered
                let awaitsNewTurn = delivery != .delivered && delivery != .steered
                armTurnEndReport(for: target.id, caller: caller, priorTurnID: priorTurnID,
                                 requiresTurnAdvance: requiresTurnAdvance, awaitsNewTurn: awaitsNewTurn)
            } else if explicitNotify == false,
                      sessionTools.pendingTurnReport(for: target.id)?.callerTaskID == caller.hostTaskID {
                sessionTools.clearPendingTurnReport(for: target.id)
            }
        }
        switch delivery {
        case .delivered:
            return .text("Delivered to task \(target.id.uuidString)\(title); it started a turn on the message." + quoted.lines)
        case .steered:
            return .text("Delivered to task \(target.id.uuidString)\(title) while it works: it reads the message at its "
                + "next step, in the same turn. wait_tasks or read_task show what it did." + quoted.lines)
        case .queued:
            return .text("Queued for task \(target.id.uuidString)\(title): it runs when that task's current turn "
                + "ends. wait_tasks or read_task show what it did." + quoted.lines)
        case .afterStart:
            return .text("Queued for task \(target.id.uuidString)\(title): that task is queued, and this follows its "
                + "first message when it starts. wait_tasks waits for it." + quoted.lines)
        case let .afterReset(resetsAt):
            return .text("Queued for task \(target.id.uuidString)\(title): a usage limit stopped it, and it continues "
                + "when the limit resets at \(resetsAt.ISO8601Format()); this message goes right after. wait_tasks or "
                + "read_task show what it did." + quoted.lines)
        case .afterAccountMove:
            return .text("Queued for task \(target.id.uuidString)\(title): it waits to move to another account, and "
                + "this message goes once it has moved, or once the move is cancelled or given up. wait_tasks or "
                + "read_task show what it did." + quoted.lines)
        case let .undelivered(reason):
            return .error("Not delivered to task \(target.id.uuidString)\(title): \(reason)")
        }
    }

    private func sendMessageToAgentRun(_ run: AgentRun, message: String, arguments: JSONValue,
                                       caller: SessionToolCaller) async -> AgentToolResult {
        let agent = "agent \(run.id.uuidString)"
        guard run.id != caller.id else {
            return .failure("Not sent: that is this agent.", .invalidArguments, retry: .withChanges)
        }
        guard caller.externalClient == nil, !run.isEvaluationJudge,
              let host = store.sessions.first(where: { $0.id == run.hostTaskID }) else {
            return .failure("Not sent: \(agent) takes no messages.", .refused, retry: .no)
        }
        let quoted: PersonQuotes
        switch personQuotes(arguments, caller: caller) {
        case let .success(found): quoted = found
        case let .failure(error): return error.result("Not sent")
        }
        let pastProject = run.hostTaskID != caller.hostTaskID && sessionToolIsPastProject(host, caller: caller)
        let raisesPermission = run.permission == .elevated && caller.permission < .elevated
        if pastProject || raisesPermission, sessionToolAsksPerson(caller) {
            let title = raisesPermission
                ? L10n.string("Send a message to a task that runs without asking")
                : L10n.string("Send a message to another project's task")
            let detail = L10n.format("%@ → %@", caller.title, run.name) + (project(for: host).map { " · \($0.name)" } ?? "")
                + "\n\n" + Self.cardPreview(message)
            guard await askPerson(title: title, detail: detail, caller: caller) else {
                return .failure("Not sent: the person did not approve sending it.", .refused, retry: .no)
            }
        }
        if let explicitNotify = Self.bool(arguments["notify"]), caller.id == run.callerID, caller.id == caller.hostTaskID {
            run.notifiesCaller = explicitNotify
            sessionTools.noteRunning(run)
        }
        let text = caller.id == run.callerID && quoted.quotes.isEmpty ? message
            : TaskMessage(senderID: caller.senderID, senderName: caller.title, body: message, quotes: quoted.quotes)
                .text(in: .yardlet)
        switch await deliverAgentRunMessage(text, to: run) {
        case .steered:
            return .text("Delivered to \(agent) while it works: it reads the message at its next step, in the same "
                + "turn. wait_tasks with this id returns its answer." + quoted.lines)
        case .afterStart:
            return .text("Queued for \(agent): its turn has not started yet, and this follows the message that "
                + "starts it. wait_tasks with this id waits for it." + quoted.lines)
        case .afterTurn:
            return .text("Queued for \(agent): it cannot take the message in its current turn, so this starts its "
                + "next turn in the same session once the current one ends. wait_tasks with this id returns the answer "
                + "of that turn." + quoted.lines)
        case .resumed:
            return .text("Delivered to \(agent): it started a new turn on the message in the same session. wait_tasks "
                + "with this id returns that turn's answer." + quoted.lines)
        case .waitsForRoom:
            return .text("Queued for \(agent): it continues in the same session when there is room. wait_tasks with "
                + "this id waits for it." + quoted.lines)
        case let .undelivered(reason):
            return .failure("Not delivered: \(reason)", .refused, retry: .no)
        }
    }

    enum TaskMessageReach {
        case otherProject
        case raisesPermission
    }

    func sessionToolMessageReach(to target: SessionRecord, caller: SessionToolCaller) -> TaskMessageReach? {
        let raisesPermission = sessionToolPermission(of: target) == .elevated && caller.permission < .elevated
        guard sessionToolIsPastProject(target, caller: caller) || raisesPermission, sessionToolAsksPerson(caller)
        else { return nil }
        return raisesPermission ? .raisesPermission : .otherProject
    }

    func sessionToolIsPastProject(_ target: SessionRecord, caller: SessionToolCaller) -> Bool {
        let neighbors = SessionToolPolicy.splitNeighborsShareProject
            && splitWindows.neighbors(of: caller.hostTaskID).contains(target.id)
        let sameProject = caller.projectID != nil && project(for: target)?.id == caller.projectID
        return !sameProject && !neighbors
    }

    func sessionToolReadsPastProject(_ target: SessionRecord, caller: SessionToolCaller) -> Bool {
        target.id != caller.hostTaskID && sessionToolIsPastProject(target, caller: caller)
    }

    private func sessionToolReadApproval(of targets: [SessionRecord], caller: SessionToolCaller) async -> String? {
        let outside = targets.filter { sessionToolReadsPastProject($0, caller: caller) }
        guard !outside.isEmpty, sessionToolAsksPerson(caller) else { return nil }
        let title = outside.count == 1 ? L10n.string("Read another project's task") : L10n.string("Read other projects' tasks")
        let detail = outside.map { sessionToolCardLine(to: $0, caller: caller) }.joined(separator: "\n")
        let allowed = await askPerson(title: title, detail: detail, caller: caller)
        return allowed ? nil : "the person did not approve reading another project's task."
    }

    private func sessionToolMessageApproval(to target: SessionRecord, message: String,
                                            caller: SessionToolCaller) async -> String? {
        guard let reach = sessionToolMessageReach(to: target, caller: caller) else { return nil }
        let title = reach == .raisesPermission
            ? L10n.string("Send a message to a task that runs without asking")
            : L10n.string("Send a message to another project's task")
        let allowed = await askPerson(title: title, detail: sessionToolMessageDetail(to: target, message, caller: caller),
                                      caller: caller)
        return allowed ? nil : "the person did not approve sending it."
    }

    func sessionToolMessageDetail(to target: SessionRecord, _ message: String, caller: SessionToolCaller) -> String {
        sessionToolCardLine(to: target, caller: caller) + "\n\n" + Self.cardPreview(message)
    }

    func sessionToolCardLine(to target: SessionRecord, caller: SessionToolCaller) -> String {
        L10n.format("%@ → %@", caller.title, target.title) + (project(for: target).map { " · \($0.name)" } ?? "")
    }

    static func cardPreview(_ text: String) -> String {
        String(text.prefix(600)) + (text.count > 600 ? "…" : "")
    }

    func deliverTaskMessage(_ message: TaskMessage, to target: SessionRecord) async -> TaskMessageDelivery {
        await deliverMessage(.taskMessage(message), to: target)
    }

    func deliverMessage(_ message: TaskDeliveryText, to target: SessionRecord) async -> TaskMessageDelivery {
        guard let target = store.sessions.first(where: { $0.id == target.id }) else {
            return .undelivered("that task no longer exists.")
        }
        if let reason = firstBlocker(of: target, among: TaskBlocker.turningBackTaskMessages)?.turnsBackTaskMessage {
            return .undelivered(reason)
        }
        switch sendRefusal(for: target) {
        case .heldElsewhere?: return .undelivered("another app holds that task's conversation.")
        case .folderMissing?: return .undelivered("that task's folder no longer exists.")
        case .switchUnsettled?: return .undelivered("that task is still checking whether its last message reached another AI.")
        case nil: break
        }
        if sessionTools.isArchivingSelf(target.id) {
            return .undelivered("that task is archiving itself; its conversation is ending.")
        }
        let text = message.text(for: target)
        if sessionTools.appendMessage(text, toQueued: target.id) { return .afterStart }
        if let resetsAt = continuations.holdUntilUsageLimitResets(HarnessUserInput(text: text), for: target.id) {
            return .afterReset(resetsAt)
        }
        let isRunning = target.status == .running || target.status == .waitingForApproval
        if continuations.holdUntilAccountMoves(HarnessUserInput(text: text), for: target.id) {
            return .afterAccountMove
        }
        if let limit = planLimit(for: target) { return .undelivered(limit.toolMessage) }
        continuations.unstartedByStop.remove(target.id)
        let previousError = errorBySessionID[target.id]
        let steers = FollowUpPolicy(harness: target.harness)?.steers == true
        if !isRunning { sessionTools.activePersonTurnSessionIDs.remove(target.id) }
        let isTaken: Bool
        var startsTurn = false
        if target.harness == .codex {
            let hasTurn = codexPresentationBySessionID[target.id]?.activeTurnID != nil
            startsTurn = isRunning && !hasTurn
            isTaken = await submitCodex(CodexComposerDraft(inputs: [.text(text)]),
                                        action: isRunning && hasTurn ? .steer : .automatic, to: target, returning: .sender)
        } else if isRunning {
            guard FollowUpPolicy(harness: target.harness) != nil else {
                return .undelivered("that task is working and its harness takes no queued messages; send it when "
                    + "the turn ends.")
            }
            isTaken = await submitFollowUp(HarnessUserInput(text: text), action: steers ? .steer : .queue, to: target,
                                           returning: .sender)
        } else {
            isTaken = await send(HarnessUserInput(text: text), to: target, returning: .sender)
        }
        guard isTaken else {
            if continuations.unstartedByStop.contains(target.id) {
                return .undelivered("the person stopped that task before the message reached it; don't send it again "
                    + "unless they ask.")
            }
            if let error = errorBySessionID[target.id], error != previousError { return .undelivered(error) }
            return .undelivered(sendRefusal(for: target)?.message ?? errorBySessionID[target.id]
                ?? "that task could not take the message; try again shortly.")
        }
        guard isRunning else {
            continuations.otherWorkStarted(in: target.id)
            return .delivered
        }
        if startsTurn { return followUps.queue(for: target.id).isEmpty ? .delivered : .queued }
        return steers ? .steered : .queued
    }

    private func waitTasks(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        guard case let .array(values)? = arguments["ids"] else { return .error("ids is required.") }
        let references = values.compactMap { $0.stringValue?.trimmingCharacters(in: .whitespaces) }
        guard !references.isEmpty, references.count == values.count else {
            return .failure("ids must be task ids or agent ids.", .invalidArguments, retry: .withChanges)
        }
        guard references.count <= SessionToolCatalog.maximumWaitTargets else {
            return .error("At most \(SessionToolCatalog.maximumWaitTargets) ids.")
        }
        var ids: [UUID] = []
        var tasks: [SessionRecord] = []
        for reference in references {
            if let id = UUID(uuidString: reference), let run = sessionTools.run(id) {
                if run.hostTaskID != caller.hostTaskID {
                    guard let host = store.sessions.first(where: { $0.id == run.hostTaskID }) else {
                        return .failure("Not waited for: the task that runs \(reference) is gone.", .refused, retry: .no)
                    }
                    if !tasks.contains(where: { $0.id == host.id }) { tasks.append(host) }
                }
                ids.append(id)
                continue
            }
            switch await sessionToolTask(reference, caller: caller) {
            case let .success(task) where task.id == caller.hostTaskID:
                return .failure("\(reference) is this task, which cannot wait for itself.", .invalidArguments,
                                retry: .withChanges)
            case let .success(task):
                ids.append(task.id)
                tasks.append(task)
            case let .failure(error): return error.result()
            }
        }
        if let reason = await sessionToolReadApproval(of: tasks, caller: caller) {
            return .failure("Not waited for: \(reason)", .refused, retry: .no)
        }
        let requested = Self.integer(arguments["timeout_seconds"]).map { Duration.seconds(max(0, $0)) }
            ?? SessionToolPolicy.waitDefault
        var activeWaitedRuns = ids.compactMap { sessionTools.run($0) }
        var activeWaitedTaskIDs = caller.externalClient == nil && caller.id == caller.hostTaskID
            ? Set(ids.filter { sessionTools.run($0) == nil }) : []
        for run in activeWaitedRuns { run.waitingCalls += 1 }
        for id in activeWaitedTaskIDs { sessionTools.beginWaiting(callerTaskID: caller.hostTaskID, for: id) }
        defer {
            for run in activeWaitedRuns { run.waitingCalls -= 1 }
            for id in activeWaitedTaskIDs { sessionTools.endWaiting(callerTaskID: caller.hostTaskID, for: id) }
        }
        _ = await waitForAny(ids, timeout: min(requested, caller.remaining))
        let states = ids.map { sessionToolOutcome(of: $0) }
        for run in activeWaitedRuns { run.waitingCalls -= 1 }
        activeWaitedRuns.removeAll()
        for (id, state) in zip(ids, states) where !state.ended && activeWaitedTaskIDs.remove(id) != nil {
            sessionTools.endWaiting(callerTaskID: caller.hostTaskID, for: id)
        }
        for (id, state) in zip(ids, states) where state.kind == "task" && state.ended {
            if activeWaitedTaskIDs.contains(id) {
                await consumePendingTurnReportIfSettled(for: id, callerTaskID: caller.hostTaskID)
            }
            if state.answer != nil {
                await sessionToolNoteParentRead(of: id, by: caller)
            }
        }
        return .text(SessionToolText.json(states))
    }

    func sessionToolNoteParentRead(of id: UUID, by caller: SessionToolCaller) async {
        await sessionToolNoteParentRead(of: id, byParentID: caller.id)
    }

    func sessionToolNoteParentRead(of id: UUID, byParentID parentID: UUID) async {
        guard let child = store.sessions.first(where: { $0.id == id }), child.parentTaskID == parentID,
              child.hasUnreadUpdate, !child.isParentRead,
              TaskAttentionProjection.endedWithResult(child, detail: taskAttentionDetails[id]) else { return }
        await store.markParentRead(id: id)
    }

    func turnEndReached(_ targetID: UUID?, from id: UUID) -> Bool {
        guard (taskAttentionDetails[id] ?? .none).leavesOnlyAResult,
              store.sessions.first(where: { $0.id == id })?.status != .failed else { return false }
        return latestTurnEndsWithSessionToolCall(SessionToolCatalog.sendMessageToTask, in: id, targetTaskID: targetID)
    }

    func turnEndReachedParent(_ id: UUID) -> Bool {
        guard sessionTools.reportedToParent.contains(id) else { return false }
        return turnEndReached(store.sessions.first(where: { $0.id == id })?.parentTaskID, from: id)
    }

    struct SessionToolOutcome: Encodable, Equatable {
        var id: String
        var kind: String
        var title: String?
        var link: String?
        var state: String
        var ended: Bool
        var answer: String?
        var approvalIn: String?
        var asks: [String]?
    }

    func sessionToolOutcome(of id: UUID) -> SessionToolOutcome {
        if let run = sessionTools.run(id) {
            let asks = run.pendingRequests.map(\.title)
            return SessionToolOutcome(
                id: id.uuidString, kind: "agent", title: run.harness.displayName, state: run.state.word,
                ended: run.state.isFinished, answer: run.currentAnswer.map(Self.answerExcerpt),
                approvalIn: agentRunApprovalPlace(run), asks: asks.isEmpty ? nil : asks)
        }
        guard let session = store.sessions.first(where: { $0.id == id }) else {
            return SessionToolOutcome(id: id.uuidString, kind: "task", state: "gone", ended: true)
        }
        if sessionTools.isQueued(id) {
            return SessionToolOutcome(id: id.uuidString, kind: "task", title: session.title,
                                      link: SessionToolText.link(title: session.title, taskID: id), state: "queued", ended: false)
        }
        let state = TaskAttentionProjection.state(of: session, detail: taskAttentionDetails[id],
                                                  isShellBusy: shellBusySessionIDs.contains(id))
        let presentation = sessionToolPresentation(of: session) { $0.indices.suffix(1) }
        let wasStopped = wasStoppedByPerson(session, lastTurn: presentation.turns.last)
        return SessionToolOutcome(
            id: id.uuidString, kind: "task", title: session.title,
            link: SessionToolText.link(title: session.title, taskID: id),
            state: wasStopped ? AgentRun.State.stopped.word : SessionToolText.stateWord(state),
            ended: !Self.isWorking(session),
            answer: session.status == .running || wasStopped ? nil : Self.latestAnswer(in: presentation).map(Self.answerExcerpt))
    }

    private func wasStoppedByPerson(_ session: SessionRecord, lastTurn: @autoclosure () -> ConversationTurn?) -> Bool {
        guard !Self.isWorking(session), session.status != .failed, session.completionState != .completed else { return false }
        return continuations.stoppedByPerson.contains(session.id)
            || session.completionState == SessionCompletionState.none && lastTurn()?.status == .interrupted
    }

    func sessionToolWaitCeiling(for harness: HarnessKind) -> Duration {
        sessionTools.waitCeilingOverride ?? SessionToolPolicy.waitCeiling(for: harness)
    }

    func hasWorkBesideTurn(_ session: SessionRecord) -> Bool {
        isShellCommandRunning(in: session) || sessionToolHasBackgroundTasks(session.id)
            || sessionTools.runs(hostedBy: session.id).contains { !$0.state.isFinished }
    }

    func runsProgramInTerminal(_ taskID: UUID) -> Bool {
        taskWorkspaces.loadedState(for: taskID)?.terminals.contains(where: \.isRunningProgram) == true
    }

    static func isWorking(_ session: SessionRecord) -> Bool {
        session.status == .running || session.status == .waitingForApproval
    }

    static func latestAnswer(in presentation: ConversationPresentation) -> String? {
        presentation.turns.last.flatMap { ConversationTurnLayout.answerText($0.work + $0.answers) }
    }

    static func latestReply(in presentation: ConversationPresentation) -> String? {
        if let answer = latestAnswer(in: presentation) { return answer }
        guard let turn = presentation.turns.last else { return nil }
        for item in (turn.work + turn.answers).reversed() {
            if item.isPersonMessage { break }
            switch item.kind {
            case let .answer(text, _), let .commentary(text, _), let .proposedPlan(text, _):
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { return words }
            default:
                continue
            }
        }
        return nil
    }

    func latestTurnID(of session: SessionRecord) -> String? {
        sessionToolPresentation(of: session, reading: { _ in 0..<0 }).turns.last?.id
    }

    static func answerExcerpt(_ text: String) -> String {
        text.count > 8_000 ? String(text.prefix(8_000)) + "\n[cut at 8000 characters; read_task reads more]" : text
    }

    @discardableResult
    func waitForAny(_ ids: [UUID], timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            let look = ContinuousClock.now
            for id in ids where sessionToolTargetSettled(id) { return true }
            guard look < deadline, !Task.isCancelled else { return false }
            await taskWaits.wait(for: ids, since: look, spacing: taskWaitTiming.toolSpacing,
                                 fallback: min(taskWaitTiming.toolFallback, look.duration(to: deadline)))
        }
    }

    private func sessionToolTargetSettled(_ id: UUID) -> Bool {
        if let run = sessionTools.run(id) { return run.state.isFinished || run.state == .waitingForApproval }
        guard let session = store.sessions.first(where: { $0.id == id }) else { return true }
        return session.status == .waitingForApproval
            || (!Self.isWorking(session) && continuations.stoppedByPerson.contains(id))
            || firstBlocker(of: session, among: TaskBlocker.keepingTaskAtWork) == nil
    }

    func createChildTask(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        let prompt = (arguments["prompt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return .error("Not created: prompt is required.") }
        guard prompt.count <= SessionToolCatalog.maximumMessageLength, !prompt.hasPrefix("/") else {
            return .error("Not created: the prompt must be words, not a slash command, and at most "
                + "\(SessionToolCatalog.maximumMessageLength) characters.")
        }
        let quoted: PersonQuotes
        switch personQuotes(arguments, caller: caller) {
        case let .success(found): quoted = found
        case let .failure(error): return error.result("Not created")
        }
        let harness: HarnessKind
        switch sessionToolHarness(arguments["harness"], default: caller.harness) {
        case let .success(value): harness = value
        case let .failure(error): return error.result("Not created")
        }
        let parentTaskID: UUID?
        switch await createdTaskParent(arguments, caller: caller) {
        case let .success(value): parentTaskID = value
        case let .failure(error): return error.result("Not created")
        }
        if let refusal = await sessionToolSpawnRefusal(.task(under: parentTaskID), caller: caller) {
            return .failure("Not created: \(refusal)", .refused, retry: .no)
        }
        if caller.permission == .readOnly, Self.readOnlyOptions(for: harness) == nil {
            return .failure("Not created: this task is read only, and Yardlet cannot run "
                + "\(harness.displayName) read only.", .refused, retry: .no)
        }
        var options: [String: String]
        switch Self.providerOptions(for: harness, model: arguments["model"]?.stringValue,
                                    effort: arguments["effort"]?.stringValue) {
        case let .success(value): options = sessionToolInheritedOptions(harness: harness, caller: caller, chosen: value)
        case let .failure(error): return error.result("Not created")
        }
        if let mode = arguments["permissionMode"]?.stringValue?.trimmingCharacters(in: .whitespaces) {
            switch sessionToolPermission(mode, harness: harness, caller: caller, subject: "the task",
                                         personChooses: "New Task") {
            case let .success(permission): options = Self.options(options, withPermission: permission, harness: harness)
            case let .failure(error): return error.result("Not created")
            }
        }
        guard let runtime = runtimeSelections.selectedURL(for: harness) else {
            return .failure("Not created: \(harness.displayName) is not set up in Yardlet.", .refused, retry: .no)
        }
        let account: AccountStart
        switch await assignAccount(harness: harness, model: Self.modelOption(options, harness: harness),
                                   requested: arguments["account"]?.stringValue) {
        case let .success(value): account = value
        case let .failure(error): return error.result("Not created")
        }
        let chat = Self.bool(arguments["chat"]) == true
        if chat, !(arguments["project"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            return .error("Not created: chat starts the task with no project, so it takes no project.")
        }
        let place: (folder: URL, project: Project?)
        if chat {
            do { place = (try ChatWorkspaces.makeFolder(in: projects.chatRoot), nil) } catch {
                return .error("Not created: Yardlet could not make the chat's folder: \(error.localizedDescription)")
            }
        } else {
            switch sessionToolPlace(arguments["project"]?.stringValue, caller: caller) {
            case let .success(value): place = value
            case let .failure(error): return error.result("Not created")
            }
        }
        if !chat, sessionToolPlaceReachesPast(folder: place.folder, project: place.project, caller: caller),
           sessionToolAsksPerson(caller) {
            let detail = L10n.format("%@ → %@", caller.title,
                                     place.project?.name ?? place.folder.nativePath)
                + "\n\n" + Self.cardPreview(prompt)
            guard await askPerson(title: L10n.string("Create a task in another project"), detail: detail,
                                  caller: caller) else {
                return .failure("Not created: the person did not approve a task in another project.", .refused, retry: .no)
            }
        }
        let besideMovedChat = !chat && place.project == nil && place.folder == caller.workspaceURL
            && store.sessions.first { $0.id == caller.hostTaskID }?.isMovedToChats == true
        let child = await createSession(
            harness: harness, workspaceURL: place.folder, runtimeExecutableURL: runtime,
            title: SessionTitleProjection.provisionalTitle(from: prompt), initialPrompt: prompt,
            connection: account.connection, projectID: place.project?.id,
            providerOptions: options, selectsSession: false, parentTaskID: parentTaskID,
            holdsInitialPrompt: true, isMovedToChats: besideMovedChat)
        guard let child else {
            if chat, (try? FileManager.default.contentsOfDirectory(atPath: place.folder.path(percentEncoded: false)))?
                .isEmpty == true {
                try? FileManager.default.removeItem(at: place.folder)
            }
            return .error("Not created: \(bootstrapError ?? "Yardlet could not start the task.")")
        }
        sessionTools.noteMadeTask(child.id)
        sessionTools.noteStarted(child.id, by: caller.id)
        accountAssignments.record(account.assignment, for: child.id)
        let first = TaskMessage(senderID: caller.senderID, senderName: caller.title, body: prompt,
                                relation: caller.externalClient == nil ? .parent : .external,
                                quotes: quoted.quotes).text(in: .yardlet)
        let wait = Self.bool(arguments["wait"]) == true
        let notifies = Self.bool(arguments["notify"]) != false
        var waitingRegistered = wait && caller.externalClient == nil && caller.id == caller.hostTaskID
        if waitingRegistered { sessionTools.beginWaiting(callerTaskID: caller.hostTaskID, for: child.id) }
        defer { if waitingRegistered { sessionTools.endWaiting(callerTaskID: caller.hostTaskID, for: child.id) } }
        guard admitSessionToolStart(child.id, callerID: caller.id) else {
            sessionTools.enqueue(SessionToolCenter.QueuedStart(
                id: child.id, callerID: caller.id, hostTaskID: caller.externalClient == nil ? caller.hostTaskID : nil,
                firstMessage: first) { [weak self] start in
                await self?.startQueuedChildTask(start)
            })
            if notifies {
                armTurnEndReport(for: child.id, caller: caller, priorTurnID: nil,
                                 requiresTurnAdvance: true, awaitsNewTurn: true)
            }
            let queued = "Queued task \(child.id.uuidString) (\(child.title)), \(createdTaskPlacement(parentTaskID, caller: caller)); it starts when "
                + "there is room. wait_tasks with this id waits for it." + quoted.lines + "\n"
                + Self.createdTaskLinkLine(child) + account.toolLines
            guard wait else { return .text(queued) }
            let ended = await waitForAny([child.id], timeout: caller.remaining)
            let outcome = sessionToolOutcome(of: child.id)
            if (!ended || !outcome.ended), waitingRegistered {
                waitingRegistered = false
                sessionTools.endWaiting(callerTaskID: caller.hostTaskID, for: child.id)
            }
            if ended && outcome.ended {
                await consumePendingTurnReportIfSettled(for: child.id, callerTaskID: caller.hostTaskID)
                if outcome.answer != nil { await sessionToolNoteParentRead(of: child.id, by: caller) }
            }
            return createdChildResult(child.id, ended: ended, quoted: quoted, account: account)
        }
        sessionTools.starting.insert(child.id)
        await startHeldTask(child, text: first)
        sessionTools.starting.remove(child.id)
        if let error = errorBySessionID[child.id] {
            return .error("Created task \(child.id.uuidString), but its first message failed: \(error)")
        }
        if continuations.unstartedByStop.contains(child.id) {
            return .error("Created task \(child.id.uuidString), but the person stopped it before its first turn began; "
                + "its message stays there unsent. Don't send it again unless they ask.")
        }
        if notifies {
            armTurnEndReport(for: child.id, caller: caller, priorTurnID: nil,
                             requiresTurnAdvance: true, awaitsNewTurn: false)
        }
        guard wait else {
            return .text("Created task \(child.id.uuidString) (\(child.title)), \(createdTaskPlacement(parentTaskID, caller: caller)); its first "
                + "turn is running. wait_tasks or read_task show its answer." + quoted.lines + "\n"
                + Self.createdTaskLinkLine(child)
                + account.toolLines)
        }
        let ended = await waitForAny([child.id], timeout: caller.remaining)
        let outcome = sessionToolOutcome(of: child.id)
        if (!ended || !outcome.ended), waitingRegistered {
            waitingRegistered = false
            sessionTools.endWaiting(callerTaskID: caller.hostTaskID, for: child.id)
        }
        if ended && outcome.ended {
            await consumePendingTurnReportIfSettled(for: child.id, callerTaskID: caller.hostTaskID)
            if outcome.answer != nil { await sessionToolNoteParentRead(of: child.id, by: caller) }
        }
        return createdChildResult(child.id, ended: ended, quoted: quoted, account: account)
    }

    private func createdTaskParent(_ arguments: JSONValue,
                                   caller: SessionToolCaller) async -> Result<UUID?, SessionToolError> {
        let reference = arguments["parent_task_id"]?.stringValue?.trimmingCharacters(in: .whitespaces) ?? ""
        if Self.bool(arguments["topLevel"]) == true {
            guard reference.isEmpty else {
                return .failure(SessionToolError(message: "give topLevel or parent_task_id, not both."))
            }
            return .success(nil)
        }
        guard !reference.isEmpty, reference != SessionToolCatalog.selfReference else { return .success(caller.hostTaskID) }
        switch await sessionToolTask(reference, caller: caller) {
        case let .success(parent): return .success(parent.id)
        case let .failure(error):
            return .failure(SessionToolError(message: error.message + " Omit parent_task_id to nest it under this task.",
                                             failure: error.failure))
        }
    }

    private func createdTaskPlacement(_ parentTaskID: UUID?, caller: SessionToolCaller) -> String {
        guard let parentTaskID else { return "as a top-level task" }
        return parentTaskID == caller.hostTaskID ? "nested under this task" : "nested under task \(parentTaskID.uuidString)"
    }

    private static func createdTaskLinkLine(_ task: SessionRecord) -> String {
        "Link: " + SessionToolText.link(title: task.title, taskID: task.id) + "\n"
    }

    private func createdChildResult(_ id: UUID, ended: Bool, quoted: PersonQuotes, account: AccountStart) -> AgentToolResult {
        let note = ended ? "" : sessionTools.isQueued(id)
            ? " It is queued and starts when there is room; wait_tasks with this id waits for it."
            : " It is still running; wait_tasks with this id waits again."
        return .text("Created task \(id.uuidString).\(note)\(quoted.lines)\n\(account.toolLines)\n"
            + SessionToolText.json(sessionToolOutcome(of: id)))
    }

    private func archiveTasks(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        guard case let .array(values)? = arguments["task_ids"] else { return .error("Not archived: task_ids is required.") }
        let references = values.compactMap { $0.stringValue?.trimmingCharacters(in: .whitespaces) }
        guard !references.isEmpty, references.count == values.count, !references.contains("") else {
            return .error("Not archived: task_ids must be task ids from list_tasks.")
        }
        var seen = Set<String>()
        let unique = references.filter { reference in
            let resolved = reference == SessionToolCatalog.selfReference ? caller.hostTaskID.uuidString : reference
            return seen.insert(resolved.uppercased()).inserted
        }
        guard unique.count <= SessionToolCatalog.maximumArchiveTargets else {
            return .error("Not archived: at most \(SessionToolCatalog.maximumArchiveTargets) task ids at once.")
        }
        let callsBefore = sessionToolCallRecords(named: SessionToolCatalog.archiveTask, in: caller.hostTaskID)
        var results: [ArchivedTaskResult] = []
        for reference in unique {
            switch await sessionToolTask(reference, caller: caller) {
            case let .success(session):
                results.append(ArchivedTaskResult(taskId: session.id.uuidString, title: session.title,
                                                  reason: await sessionToolArchiveCheck(session, caller: caller)))
            case let .failure(error) where error.failure?.kind == .archived:
                results.append(ArchivedTaskResult(taskId: reference, reason: "it is already archived.", retry: .no))
            case let .failure(error):
                results.append(ArchivedTaskResult(taskId: reference, reason: error.message,
                                                  retry: error.failure?.retry ?? .withChanges))
            }
        }
        let selfIndex = results.firstIndex { $0.taskId == caller.hostTaskID.uuidString && $0.title != nil }
        var cascade = SelfArchiveCascade()
        if let selfIndex, results[selfIndex].reason == nil {
            if sessionTools.isArchivingSelf(caller.hostTaskID) {
                results[selfIndex].reason = Self.alreadyArchivingSelf
            } else {
                (results[selfIndex].reason, cascade) = await sessionToolSelfArchiveCheck(caller: caller)
            }
        }
        var alsoArchived: [ChildTaskResult]?
        var keptChildTasks: [ChildTaskResult]?
        let candidates = results.indices.filter { results[$0].title != nil && results[$0].reason == nil }
        if !candidates.isEmpty {
            let targets = candidates.compactMap { index in store.sessions.first { $0.id.uuidString == results[index].taskId } }
            let archivesSelf = targets.contains { $0.id == caller.hostTaskID }
            let joining = cascade.with.filter { child in !targets.contains { $0.id == child.id } }
            let count = targets.count + joining.count
            let title = archivesSelf && count == 1 ? L10n.string("Archive this task")
                : count == 1 ? L10n.string("Archive task") : L10n.format("Archive %lld tasks", Int64(count))
            func line(_ task: SessionRecord) -> String {
                "• " + task.title + (project(for: task).map { " · \($0.name)" } ?? "")
            }
            var detail = (targets.map { task in
                task.id == caller.hostTaskID ? L10n.format("%@ (this task)", line(task)) : line(task)
            } + joining.map { L10n.format("%@ (started by this task)", line($0)) }).joined(separator: "\n")
            if archivesSelf {
                detail += "\n\n" + L10n.string("This task's turn stops after this call, and its conversation ends.")
            }
            let allowed = sessionToolAsksPerson(caller)
                ? await askPerson(title: title, detail: detail, caller: caller) : true
            if allowed {
                var approved: [SessionRecord] = []
                var archivingSelf = false
                for index in candidates {
                    guard let task = store.sessions.first(where: { $0.id.uuidString == results[index].taskId }) else {
                        results[index].reason = "that task is no longer listed."
                        continue
                    }
                    if task.id == caller.hostTaskID {
                        let (refusal, now) = await sessionToolSelfArchiveCheck(caller: caller)
                        if let refusal {
                            results[index].reason = refusal
                            continue
                        }
                        let named = Set((joining + targets).map(\.id))
                        cascade = SelfArchiveCascade(
                            with: now.with.filter { named.contains($0.id) },
                            kept: now.kept + now.with.filter { !named.contains($0.id) }.map { (task: $0, reason: nil) })
                        archivingSelf = true
                    } else if let refusal = await sessionToolArchiveCheck(task, caller: caller) {
                        results[index].reason = refusal
                    } else {
                        approved.append(task)
                    }
                }
                for outcome in approved.isEmpty ? [] : await archive(approved) {
                    guard let index = results.firstIndex(where: { $0.taskId == outcome.sessionID.uuidString }) else { continue }
                    results[index].archived = outcome.failure == nil
                    results[index].reason = outcome.failure
                    results[index].worktree = outcome.worktreeNotice
                }
                if archivingSelf, let selfIndex {
                    let joiningNow = cascade.with.filter { child in store.sessions.contains { $0.id == child.id } }
                    results[selfIndex].archived = true
                    alsoArchived = joiningNow.isEmpty ? nil : joiningNow.map { ChildTaskResult(taskId: $0.id.uuidString, title: $0.title) }
                    keptChildTasks = cascade.kept.isEmpty ? nil : cascade.kept.map {
                        ChildTaskResult(taskId: $0.task.id.uuidString, title: $0.task.title, reason: $0.reason)
                    }
                    archiveSelfAfterResult(caller: caller, with: joiningNow.map(\.id), callsBefore: callsBefore)
                }
            } else {
                for index in candidates {
                    results[index].reason = "the person did not approve archiving it."
                    results[index].retry = .no
                }
            }
        }
        for index in results.indices where !results[index].archived && results[index].retry == nil {
            guard let reason = results[index].reason else { continue }
            results[index].retry = Self.lastingArchiveRefusals.contains(reason) ? .no : .later
        }
        let archivedCount = results.filter(\.archived).count
        let archivesSelf = selfIndex.map { results[$0].archived } == true
        var note: String?
        if archivesSelf {
            note = "This task is archived as soon as its harness has this result: its turn stops here and the "
                + "conversation ends, so do nothing more in it. The person can unarchive it from Archived tasks "
                + "in the sidebar."
        } else if archivedCount > 0 {
            note = "The person can unarchive them from Archived tasks in the sidebar."
        }
        let report = ArchiveTasksReport(
            archived: archivedCount, notArchived: results.count - archivedCount, tasks: results,
            alsoArchived: alsoArchived, keptChildTasks: keptChildTasks, note: note)
        let text = SessionToolText.json(report)
        return archivedCount > 0 ? .text(text) : .error(text)
    }

    private struct ArchiveTasksReport: Encodable {
        var archived: Int
        var notArchived: Int
        var tasks: [ArchivedTaskResult]
        var alsoArchived: [ChildTaskResult]?
        var keptChildTasks: [ChildTaskResult]?
        var note: String?
    }

    private struct ArchivedTaskResult: Encodable {
        var taskId: String
        var title: String?
        var archived = false
        var reason: String?
        var worktree: String?
        var retry: AgentToolFailure.Retry?
    }

    static let lastingArchiveRefusals: Set<String> = [unsentDraftRefusal, subagentArchivesHostRefusal, alreadyArchivingSelf]
    static let unsentDraftRefusal = "the person has an unsent draft in it."
    static let subagentArchivesHostRefusal = "a subagent cannot archive the task it runs in."
    static let alreadyArchivingSelf = "this task is already being archived."

    private struct ChildTaskResult: Encodable {
        var taskId: String
        var title: String
        var reason: String?
    }

    func sessionToolArchiveRefusal(_ session: SessionRecord, caller: SessionToolCaller) -> String? {
        if session.id == caller.hostTaskID { return sessionToolSelfArchiveRefusal(session, caller: caller) }
        return archiveRefusal(for: session)
    }

    func archiveRefusal(for session: SessionRecord) -> String? {
        if let request = TaskAttentionProjection.waitingRequest(of: session, detail: taskAttentionDetails[session.id]) {
            return request == .input ? "it waits for the person's answer." : "it waits for the person's approval."
        }
        if sessionToolWaitsForPerson(in: session.id) { return "it waits for the person's approval." }
        if taskAttentionDetails[session.id]?.browserWait != nil { return "a tab of its browser waits for the person." }
        if sessionTools.isQueued(session.id) { return "it is queued and has not started." }
        if Self.isWorking(session) { return "it is running." }
        if !followUps.queue(for: session.id).isEmpty { return "messages wait in its queue." }
        if isShellCommandRunning(in: session) { return "a command it started is still running." }
        if sessionTools.runs(hostedBy: session.id).contains(where: { !$0.state.isFinished }) {
            return "a subagent it started is still running."
        }
        if sessionToolHasBackgroundTasks(session.id) { return "a background command or agent it started is still running." }
        if isHeld(session, by: TaskBlocker.holdingOffActions)
            || unarchivingSessionIDs.contains(session.id) {
            return "that task is changing (an account switch or an edit); try again shortly."
        }
        if composerDrafts.tasks.existingDraft(for: session.id)?.snapshot.isEmpty == false {
            return Self.unsentDraftRefusal
        }
        return nil
    }

    func sessionToolSelfArchiveRefusal(_ session: SessionRecord, caller: SessionToolCaller) -> String? {
        if caller.id != caller.hostTaskID { return Self.subagentArchivesHostRefusal }
        if let request = taskAttentionDetails[session.id]?.pendingRequest {
            return request == .input ? "it waits for the person's answer." : "it waits for the person's approval."
        }
        if sessionTools.runs(hostedBy: session.id).contains(where: { !$0.state.isFinished }) {
            return "a subagent it started is still running."
        }
        if isShellCommandRunning(in: session) { return "a command it started is still running." }
        if sessionToolHasBackgroundTasks(session.id) { return "a background command or agent it started is still running." }
        if !followUps.queue(for: session.id).isEmpty { return "messages wait to be sent after its turn." }
        if isHeld(session, by: TaskBlocker.holdingOffActions)
            || unarchivingSessionIDs.contains(session.id) {
            return "that task is changing (an account switch or an edit); try again shortly."
        }
        if composerDrafts.tasks.existingDraft(for: session.id)?.snapshot.isEmpty == false {
            return Self.unsentDraftRefusal
        }
        return nil
    }

    func sessionToolHasBackgroundTasks(_ taskID: UUID) -> Bool {
        hasBackgroundTasks(taskID)
    }

    func sessionToolArchiveCheck(_ session: SessionRecord, caller: SessionToolCaller) async -> String? {
        if let refusal = sessionToolArchiveRefusal(session, caller: caller) { return refusal }
        if await codexBackgroundTerminals(of: session)?.isEmpty == false {
            return "a background terminal it started is still running."
        }
        return nil
    }

    func sessionToolSelfArchiveCheck(caller: SessionToolCaller) async -> (String?, SelfArchiveCascade) {
        guard let task = store.sessions.first(where: { $0.id == caller.hostTaskID }) else {
            return ("that task is no longer listed.", SelfArchiveCascade())
        }
        if let refusal = await sessionToolArchiveCheck(task, caller: caller) { return (refusal, SelfArchiveCascade()) }
        let cascade = await sessionToolSelfArchiveCascade(of: task, caller: caller)
        return (cascade.hold, cascade)
    }

    struct SelfArchiveCascade {
        var with: [SessionRecord] = []
        var kept: [(task: SessionRecord, reason: String?)] = []
        var hold: String?
    }

    func sessionToolSelfArchiveCascade(of task: SessionRecord, caller: SessionToolCaller) async -> SelfArchiveCascade {
        var cascade = SelfArchiveCascade()
        var visited: Set<UUID> = [task.id]
        var parents = [task]
        while !parents.isEmpty {
            let parent = parents.removeFirst()
            for child in sessionToolChildTasks(of: parent.id) where visited.insert(child.id).inserted {
                let refusal = await sessionToolArchiveCheck(child, caller: caller)
                var goesWithIt = sessionToolSharesPlace(child, with: parent)
                if !goesWithIt, refusal == nil {
                    goesWithIt = await sessionToolChildHasSettled(child, caller: caller, visited: visited)
                }
                guard goesWithIt else {
                    cascade.kept.append((task: child, reason: refusal))
                    continue
                }
                if cascade.hold == nil, let reason = refusal ?? (child.isPinned ? "it is pinned." : nil) {
                    cascade.hold = "its child task \(child.id.uuidString) (\(child.title)) works in its folder and would be "
                        + "archived with it, but \(reason)"
                }
                cascade.with.append(child)
                parents.append(child)
            }
        }
        return cascade
    }

    func sessionToolChildTasks(of taskID: UUID) -> [SessionRecord] {
        store.sessions.filter { $0.startedFromTaskID == taskID && sessionTools.madeTask($0.id) }
    }

    private func sessionToolChildHasSettled(_ child: SessionRecord, caller: SessionToolCaller, visited: Set<UUID>) async -> Bool {
        guard !child.isPinned else { return false }
        for grandchild in sessionToolChildTasks(of: child.id)
        where !visited.contains(grandchild.id) && sessionToolSharesPlace(grandchild, with: child) {
            guard await sessionToolArchiveCheck(grandchild, caller: caller) == nil,
                  await sessionToolChildHasSettled(grandchild, caller: caller, visited: visited.union([child.id]))
            else { return false }
        }
        return true
    }

    func sessionToolSharesPlace(_ child: SessionRecord, with parent: SessionRecord) -> Bool {
        Project.isSamePath(child.workspaceURL, parent.workspaceURL)
            || worktrees.layout.shareWorktree(child.workspaceURL, parent.workspaceURL)
    }

    struct SessionToolCallRecord: Equatable {
        let id: String
        let hasResult: Bool
    }

    func sessionToolCallRecords(named tool: String, in taskID: UUID) -> [SessionToolCallRecord] {
        if let turns = codexPresentationBySessionID[taskID]?.thread?.turns, !turns.isEmpty {
            return turns.flatMap(\.items).compactMap { item in
                guard case let .mcpToolCall(call) = item.content,
                      Self.unwrappedSessionToolCall(call)?.tool == tool else { return nil }
                return SessionToolCallRecord(id: item.id, hasResult: item.lifecycle == .completed || call.status != "inProgress")
            }
        }
        return (transcriptBySessionID[taskID] ?? []).compactMap { entry in
            guard case let .activity(activity, state) = entry.content, Self.isSessionToolCall(activity, named: tool)
            else { return nil }
            return SessionToolCallRecord(id: activity.id, hasResult: state != .running)
        }
    }

    private static func matchesSessionToolName(_ activity: HarnessActivity, named tool: String) -> Bool {
        let names: Set<String> = ["mcp__\(AgentToolEnvironment.serverName)__\(tool)", tool]
        return [activity.kind, activity.title].contains {
            names.contains($0) || $0.hasSuffix(": \(tool)")
                || ConnectorToolLabels.yardletToolName(fromHarnessTool: $0) == tool
        }
    }

    private static func unwrappedSessionToolCall(_ call: CodexMCPToolItem) -> (tool: String, arguments: JSONValue?)? {
        guard call.server == AgentToolEnvironment.serverName else { return nil }
        if call.tool == CodeModeToolCatalog.callTool {
            guard let inner = call.arguments["tool"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !inner.isEmpty else { return nil }
            return (inner, call.arguments["arguments"])
        }
        return (call.tool, call.arguments)
    }

    private static func unwrappedSessionToolCall(_ activity: HarnessActivity, named tool: String) -> (matched: Bool, arguments: JSONValue?) {
        if matchesSessionToolName(activity, named: tool) {
            return (true, ConversationAgentRunProjection.arguments(in: activity.input))
        }
        if matchesSessionToolName(activity, named: CodeModeToolCatalog.callTool) {
            let input = ConversationAgentRunProjection.arguments(in: activity.input)
            guard input?["tool"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == tool else {
                return (false, nil)
            }
            return (true, input?["arguments"])
        }
        if AgentToolHarnessApproval.mayBeAntigravityLazyCall(kind: activity.kind),
           let input = ConversationAgentRunProjection.arguments(in: activity.input),
           let lazy = AgentToolHarnessApproval.antigravityLazyCall(kind: activity.kind, title: activity.title, input: input) {
            if lazy.tool == tool { return (true, lazy.arguments) }
            if lazy.tool == CodeModeToolCatalog.callTool,
               lazy.arguments?["tool"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == tool {
                return (true, lazy.arguments?["arguments"])
            }
        }
        return (false, nil)
    }

    private static func matchesTargetTaskID(_ arguments: JSONValue?, targetTaskID: UUID?) -> Bool {
        guard let targetTaskID,
              let raw = arguments?["task_id"]?.stringValue?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else { return true }
        return UUID(uuidString: raw) == targetTaskID
    }

    static func isSessionToolCall(_ activity: HarnessActivity, named tool: String) -> Bool {
        unwrappedSessionToolCall(activity, named: tool).matched
    }

    func latestTurnEndsWithSessionToolCall(_ tool: String, in taskID: UUID, targetTaskID: UUID? = nil) -> Bool {
        if let turns = codexPresentationBySessionID[taskID]?.thread?.turns, let turn = turns.last {
            for item in turn.items.reversed() {
                switch item.content {
                case .userMessage, .hookPrompt, .agentMessage, .plan, .reasoning, .contextCompaction, .notice: continue
                case let .mcpToolCall(call):
                    guard let unwrapped = Self.unwrappedSessionToolCall(call), unwrapped.tool == tool else { return false }
                    return Self.matchesTargetTaskID(unwrapped.arguments, targetTaskID: targetTaskID)
                default: return false
                }
            }
            return false
        }
        for entry in (transcriptBySessionID[taskID] ?? []).reversed() {
            if case let .activity(activity, _) = entry.content {
                let unwrapped = Self.unwrappedSessionToolCall(activity, named: tool)
                guard unwrapped.matched else { return false }
                return Self.matchesTargetTaskID(unwrapped.arguments, targetTaskID: targetTaskID)
            }
            if entry.opensTurn { return false }
        }
        return false
    }

    private func archiveSelfAfterResult(caller: SessionToolCaller, with children: [UUID],
                                        callsBefore: [SessionToolCallRecord]) {
        let taskID = caller.hostTaskID
        guard sessionTools.beginArchivingSelf(taskID) else { return }
        let override = sessionTools.selfArchiveWaitOverride
        let resultWait = override ?? SessionToolPolicy.selfArchiveResultWait
        let unseenWait = min(resultWait, SessionToolPolicy.selfArchiveUnseenCallWait)
        let stopWait = override ?? SessionToolPolicy.selfArchiveStopWait
        Task { [weak self] in
            guard let self else { return }
            defer { self.sessionTools.endArchivingSelf(taskID) }
            await self.waitForSessionToolResult(named: SessionToolCatalog.archiveTask, in: taskID, after: callsBefore,
                                                timeout: resultWait, unseenTimeout: unseenWait)
            guard let task = self.store.sessions.first(where: { $0.id == taskID }) else { return }
            guard await self.sessionToolArchiveCheck(task, caller: caller) == nil else {
                return self.keepAfterSelfArchive(taskID)
            }
            let wasPaused = self.followUps.isPaused(taskID)
            if Self.isWorking(task) {
                await self.interrupt(task, byPerson: false)
                let ended = await self.waitForTurnToEnd(taskID, timeout: stopWait)
                guard let current = self.store.sessions.first(where: { $0.id == taskID }) else { return }
                if ended, Self.isWorking(current) { return self.keepAfterSelfArchive(taskID, resumesQueue: !wasPaused) }
            }
            guard let task = self.store.sessions.first(where: { $0.id == taskID }) else { return }
            guard await self.sessionToolArchiveCheck(task, caller: caller) == nil else {
                return self.keepAfterSelfArchive(taskID, resumesQueue: !wasPaused)
            }
            var joining: [SessionRecord] = []
            for child in children.compactMap({ id in self.store.sessions.first { $0.id == id } }) {
                if await self.sessionToolArchiveCheck(child, caller: caller) == nil { joining.append(child) }
            }
            await self.archive([task] + joining)
        }
    }

    func waitForSessionToolResult(named tool: String, in taskID: UUID, after before: [SessionToolCallRecord],
                                  timeout: Duration, unseenTimeout: Duration) async {
        let answeredBefore = Set(before.filter(\.hasResult).map(\.id))
        let clock = ContinuousClock()
        let start = clock.now
        while !Task.isCancelled {
            guard let task = store.sessions.first(where: { $0.id == taskID }), Self.isWorking(task) else { return }
            let calls = sessionToolCallRecords(named: tool, in: taskID).filter { !answeredBefore.contains($0.id) }
            if calls.contains(where: \.hasResult) { return }
            let waited = clock.now - start
            if waited >= timeout || (calls.isEmpty && waited >= unseenTimeout) { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func waitForTurnToEnd(_ taskID: UUID, timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while true {
            guard let task = store.sessions.first(where: { $0.id == taskID }), Self.isWorking(task) else { return true }
            guard clock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func keepAfterSelfArchive(_ taskID: UUID, resumesQueue: Bool = false) {
        if resumesQueue, !continuations.stoppedByPerson.contains(taskID),
           let task = store.sessions.first(where: { $0.id == taskID }) { resumeQueue(for: task) }
        reportTaskError(L10n.string("This task was not archived: something in it changed while it stopped."), in: taskID)
    }

    struct SessionToolError: LocalizedError {
        let message: String
        var failure: AgentToolFailure?
        var errorDescription: String? { message }

        func result(_ outcome: String? = nil) -> AgentToolResult {
            let text = outcome.map { "\($0): \(message)" } ?? message.prefix(1).uppercased() + message.dropFirst()
            return failure.map { .failure(text, $0) } ?? .error(text)
        }
    }

    enum ResolvedReadTask {
        case active(SessionRecord)
        case archived(ArchivedSessionRecord)

        var session: SessionRecord {
            switch self {
            case let .active(session): session
            case let .archived(record): record.session
            }
        }
    }

    private func sessionToolTaskForRead(_ reference: String, caller: SessionToolCaller) async -> Result<ResolvedReadTask, SessionToolError> {
        let reference = reference.trimmingCharacters(in: .whitespaces)
        let id = reference == SessionToolCatalog.selfReference ? caller.hostTaskID : UUID(uuidString: reference)
        guard let id else {
            return .failure(await sessionToolUnreadTaskReference(reference, caller: caller, allowsArchived: true))
        }
        if let task = store.sessions.first(where: { $0.id == id && sessionToolShows($0, to: caller) }) {
            return .success(.active(task))
        }
        if store.archivedSessions == nil { try? await store.loadArchivedSessions() }
        if let archived = store.archivedSessions?.first(where: { $0.id == id && sessionToolShows($0.session, to: caller) }) {
            return .success(.archived(archived))
        }
        if sessionTools.run(id) != nil {
            return .failure(SessionToolError(
                message: "\(id.uuidString) is a subagent's id from run_agent, not a task's. wait_tasks gives its state "
                    + "and answer.", failure: AgentToolFailure(.invalidArguments, retry: .withChanges)))
        }
        return .failure(SessionToolError(
            message: "no task \(id.uuidString); list_tasks gives the task ids.",
            failure: AgentToolFailure(.notFound, retry: .withChanges, details: ["taskId": .string(id.uuidString)])))
    }

    func sessionToolTask(_ reference: String, caller: SessionToolCaller) async -> Result<SessionRecord, SessionToolError> {
        let reference = reference.trimmingCharacters(in: .whitespaces)
        let id = reference == SessionToolCatalog.selfReference ? caller.hostTaskID : UUID(uuidString: reference)
        guard let id else { return .failure(await sessionToolUnreadTaskReference(reference, caller: caller)) }
        if let task = store.sessions.first(where: { $0.id == id && sessionToolShows($0, to: caller) }) {
            return .success(task)
        }
        if store.archivedSessions == nil { try? await store.loadArchivedSessions() }
        if let archived = store.archivedSessions?.first(where: { $0.id == id && sessionToolShows($0.session, to: caller) }) {
            return .failure(SessionToolError(
                message: "task \(id.uuidString) (\(archived.session.title)) is archived. The person can unarchive it "
                    + "from Archived tasks in the sidebar.",
                failure: AgentToolFailure(.archived, retry: .no, details: ["taskId": .string(id.uuidString)])))
        }
        if sessionTools.run(id) != nil {
            return .failure(SessionToolError(
                message: "\(id.uuidString) is a subagent's id from run_agent, not a task's. wait_tasks gives its state "
                    + "and answer.", failure: AgentToolFailure(.invalidArguments, retry: .withChanges)))
        }
        return .failure(SessionToolError(
            message: "no task \(id.uuidString); list_tasks gives the task ids.",
            failure: AgentToolFailure(.notFound, retry: .withChanges, details: ["taskId": .string(id.uuidString)])))
    }

    private func sessionToolUnreadTaskReference(_ reference: String, caller: SessionToolCaller,
                                                allowsArchived: Bool = false) async -> SessionToolError {
        if TaskSuggestionToolCatalog.isTaskID(reference) {
            if let started = taskSuggestions.resolution(of: reference, in: caller.hostTaskID)?.startedTaskID {
                return SessionToolError(
                    message: "\(reference) is a task suggestion's id. The task the person started from it is "
                        + "\(started.uuidString): call again with that id.",
                    failure: AgentToolFailure(.invalidArguments, retry: .withChanges,
                                              details: ["taskId": .string(started.uuidString)]))
            }
            return SessionToolError(
                message: "\(reference) is a task suggestion's id from spawn_task, not a task's: dismiss_task takes it, "
                    + "and a task the person starts from it has a task id of its own in list_tasks.",
                failure: AgentToolFailure(.invalidArguments, retry: .withChanges))
        }
        let start = reference.uppercased()
        if start.count >= 4, start.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
            if store.archivedSessions == nil { try? await store.loadArchivedSessions() }
            let open = store.sessions.filter { $0.id.uuidString.hasPrefix(start) && sessionToolShows($0, to: caller) }
            let archived = (store.archivedSessions ?? []).map(\.session).filter {
                $0.id.uuidString.hasPrefix(start) && sessionToolShows($0, to: caller)
            }
            if open.count + archived.count == 1, let task = (open + archived).first {
                let state = archived.isEmpty ? "" : ", which is archived"
                return SessionToolError(
                    message: "\(reference) is not a whole task id, and Yardlet takes task ids whole. It begins the id of "
                        + "task \(task.id.uuidString) (\(task.title))\(state).",
                    failure: AgentToolFailure(.invalidArguments,
                                              retry: (archived.isEmpty || allowsArchived) ? .withChanges : .no,
                                              details: ["taskId": .string(task.id.uuidString)]))
            }
            if open.count + archived.count > 1 {
                return SessionToolError(
                    message: "\(reference) is not a whole task id, and Yardlet takes task ids whole; it begins the ids of "
                        + "\(open.count + archived.count) tasks. list_tasks gives them whole.",
                    failure: AgentToolFailure(.invalidArguments, retry: .withChanges))
            }
        }
        return SessionToolError(
            message: "\(reference) is not a task id. A task id is a whole UUID as list_tasks gives it, or \"self\" for "
                + "this task.", failure: AgentToolFailure(.invalidArguments, retry: .withChanges))
    }

    func sessionToolShows(_ task: SessionRecord, to caller: SessionToolCaller) -> Bool {
        if let allowedReadTaskIDs = caller.allowedReadTaskIDs,
           task.id != caller.hostTaskID,
           !allowedReadTaskIDs.contains(task.id) {
            return false
        }
        return caller.externalClient == nil || project(for: task)?.isHidden != true
    }

    func sessionToolHarness(_ value: JSONValue?, default fallback: HarnessKind) -> Result<HarnessKind, SessionToolError> {
        guard let raw = value?.stringValue?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return .success(fallback)
        }
        guard let harness = HarnessCatalog.harness(named: raw) else {
            return .failure(SessionToolError(message: "no harness \(raw). \(sessionToolHarnessChoices)",
                                             failure: AgentToolFailure(.invalidArguments, retry: .withChanges)))
        }
        guard runtimeSelections.selectedURL(for: harness) != nil else {
            return .failure(SessionToolError(
                message: "\(harness.displayName) is not set up in Yardlet. \(sessionToolHarnessChoices)",
                failure: AgentToolFailure(.refused, retry: .no)))
        }
        return .success(harness)
    }

    var sessionToolHarnesses: [HarnessKind] {
        HarnessCatalog.builtIns.map(\.id).filter { runtimeSelections.selectedURL(for: $0) != nil }
    }

    private var sessionToolHarnessChoices: String {
        let setUp = sessionToolHarnesses
        let others = HarnessCatalog.builtIns.map(\.id).filter { !setUp.contains($0) }
        var text = setUp.isEmpty ? "No harness is set up in Yardlet."
            : "Harness ids set up in Yardlet: " + setUp.map { "\($0.rawValue) (\($0.displayName))" }
                .joined(separator: ", ") + "."
        if !others.isEmpty { text += " Not set up: " + others.map(\.rawValue).joined(separator: ", ") + "." }
        return text + " list_accounts with an id shows its accounts and whether each is signed in."
    }

    func sessionToolInheritedOptions(harness: HarnessKind, caller: SessionToolCaller,
                                     chosen: [String: String]) -> [String: String] {
        guard let own = sessionToolCallerOptions(caller) else { return chosen }
        let readOnly = caller.permission == .readOnly ? Self.permissionOptions(for: harness, level: .readOnly) : [:]
        guard harness == caller.harness else {
            return Self.permissionOptions(for: harness, level: caller.permission)
                .merging(readOnly) { _, new in new }.merging(chosen) { _, new in new }
        }
        return Self.inheritedOptions(own.merging(readOnly) { _, new in new }, harness: harness, chosen: chosen)
    }

    func sessionToolCallerOptions(_ caller: SessionToolCaller) -> [String: String]? {
        if let run = sessionTools.run(caller.id) { return run.options }
        return store.sessions.first(where: { $0.id == caller.id })?.providerOptions
    }

    static func permissionOptions(for harness: HarnessKind, level: TaskPermissionLevel) -> [String: String] {
        switch (harness, level) {
        case (_, .elevated): PermissionStage.neverAsks.options(for: harness)
        case (.claudeCode, .readOnly): [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.plan]
        case (.codex, .readOnly): [CodexRunLocation.storageKey: CodexRunLocation.readOnly.rawValue]
        case (.antigravityCLI, .readOnly): [AntigravityPermissionMode.optionID: AntigravityPermissionMode.plan]
        default: [:]
        }
    }

    static func permissionKey(for harness: HarnessKind) -> String? {
        switch harness {
        case .claudeCode: ClaudeLaunchOption.permissionMode
        case .codex: CodexRunLocation.storageKey
        case .antigravityCLI: AntigravityPermissionMode.optionID
        default: nil
        }
    }

    func sessionToolPermission(_ value: String, harness: HarnessKind, caller: SessionToolCaller,
                               subject: String, personChooses place: String) -> Result<String?, SessionToolError> {
        guard Self.permissionKey(for: harness) != nil else {
            return .failure(SessionToolError(message: "permissionMode is for Claude Code, Codex and Antigravity; "
                + "\(harness.displayName) tasks use that harness's own default permissions."))
        }
        guard let choice = NewTaskModelChoice.permission(fromTool: value, harness: harness) else {
            let values = switch harness {
            case .codex: ScheduleToolCatalog.codexPermissionModes
            case .antigravityCLI: ScheduleToolCatalog.antigravityPermissionModes
            default: ScheduleToolCatalog.permissionModes
            }
            return .failure(SessionToolError(message: "permissionMode for \(harness.displayName) must be one of "
                + values.joined(separator: ", ") + "."))
        }
        let freedom = switch harness {
        case .claudeCode: ClaudePermissionMode.freedom(choice.permissionMode)
        case .codex: choice.codexRunLocation.freedom
        case .antigravityCLI: AntigravityPermissionMode.freedom(choice.permissionMode)
        default: Self.freedom(of: .standard)
        }
        guard freedom <= scheduleModeCeiling(caller) else {
            return .failure(SessionToolError(message: "permissionMode \(value) lets \(subject) do more without asking "
                + "than this task may; the person can choose it in \(place)."))
        }
        return .success(choice.permissionMode)
    }

    static func options(_ options: [String: String], withPermission permission: String?,
                        harness: HarnessKind) -> [String: String] {
        guard let key = permissionKey(for: harness) else { return options }
        var options = options
        options[key] = permission
        if harness == .antigravityCLI { options[StructuredHeadlessOptionID.executionMode] = nil }
        return options
    }

    static func inheritedOptions(_ parent: [String: String], harness: HarnessKind,
                                 chosen: [String: String]) -> [String: String] {
        var inherited = parent
        inherited[ClaudeLaunchOption.nextMessageSuggestions] = nil
        inherited[ClaudeLaunchOption.contextLimit] = nil
        if harness == .claudeCode, chosen[ClaudeLaunchOption.model] != nil, chosen[ClaudeLaunchOption.effort] == nil {
            inherited[ClaudeLaunchOption.effort] = nil
        }
        if harness == .antigravityCLI, chosen[StructuredHeadlessOptionID.model] != nil,
           chosen[StructuredHeadlessOptionID.reasoningEffort] == nil {
            inherited[StructuredHeadlessOptionID.reasoningEffort] = nil
        }
        return inherited.merging(chosen) { _, new in new }
    }

    static func providerOptions(for harness: HarnessKind, model: String?, effort: String?) -> Result<[String: String], SessionToolError> {
        let model = model?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let effort = effort?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        guard model != nil || effort != nil else { return .success([:]) }
        if harness == .codex, model == nil {
            return .failure(SessionToolError(message: "Codex takes an effort only with its model."))
        }
        let options = NewTaskModelChoice(model: model, effort: effort).providerOptions(for: harness)
        guard !options.isEmpty else {
            return .failure(SessionToolError(message: "Yardlet does not choose a model for \(harness.displayName) here."))
        }
        return .success(options)
    }

    func sessionToolSpawnRefusal(_ start: SessionToolStart, caller: SessionToolCaller) async -> String? {
        guard !sessionTools.isArchivingSelf(caller.hostTaskID) else {
            return "this task is archiving itself; its conversation is ending."
        }
        let limit = SessionToolPolicy.maximumDepth
        switch start {
        case .agent:
            guard caller.agentDepth < limit else {
                return "subagents nest at most \(limit) deep under a task, and this subagent is \(limit) deep already."
            }
        case let .task(under: parent?):
            if store.archivedSessions == nil { try? await store.loadArchivedSessions() }
            guard sessionToolDepth(of: parent) < limit else {
                return "tasks nest at most \(limit) deep in the sidebar, and the task it would go under is \(limit) "
                    + "deep already."
            }
        case .task(under: nil):
            break
        }
        return nil
    }

    func sessionToolRunningCount(of callerID: UUID) -> Int {
        sessionTools.started(by: callerID).filter { sessionToolStartIsRunning($0, among: nil) }.count
    }

    private struct SessionToolStartStates {
        let queued: Set<UUID>
        let working: Set<UUID>
    }

    private func sessionToolStartStates() -> SessionToolStartStates {
        SessionToolStartStates(queued: Set(sessionTools.queue.map(\.id)),
                               working: Set(store.sessions.lazy.filter(Self.isWorking).map(\.id)))
    }

    private func sessionToolStartIsRunning(_ id: UUID, among states: SessionToolStartStates?) -> Bool {
        if states?.queued.contains(id) ?? sessionTools.isQueued(id) { return false }
        if sessionTools.starting.contains(id) { return true }
        if let run = sessionTools.run(id) { return run.state != .queued && !run.state.isFinished }
        if let states { return states.working.contains(id) }
        return store.sessions.first(where: { $0.id == id }).map(Self.isWorking) ?? false
    }

    func admitSessionToolStart(_ id: UUID, callerID: UUID) -> Bool {
        admitQueuedSessionToolStarts(newcomer: (id, callerID))
    }

    @discardableResult
    func admitQueuedSessionToolStarts(newcomer: (id: UUID, callerID: UUID)? = nil) -> Bool {
        for start in sessionTools.queue {
            if let run = sessionTools.run(start.id) {
                if run.state != .queued { sessionTools.dequeue(start.id) }
            } else if let child = store.sessions.first(where: { $0.id == start.id }) {
                if start.firstMessage != nil, Self.isWorking(child), FollowUpPolicy(harness: child.harness) != nil {
                    launchQueuedStart(start)
                }
            } else {
                sessionTools.dequeue(start.id)
            }
        }
        let waiting = sessionTools.queue.map { ($0.id, $0.callerID) } + (newcomer.map { [$0] } ?? [])
        guard !waiting.isEmpty else { return true }
        let states = sessionToolStartStates()
        var running: [UUID: Int] = [:]
        for callerID in Set(waiting.map(\.1)) {
            running[callerID] = sessionTools.started(by: callerID).filter { sessionToolStartIsRunning($0, among: states) }.count
        }
        let spaced = sessionTools.lastStartAboveFloor.map { ContinuousClock.now - $0 >= SessionToolPolicy.startSpacing }
            ?? true
        let load = sessionTools.loadReader.read()
        let runningInAll = SessionToolPolicy.strainedTotal(load) == nil ? 0
            : sessionTools.allStarted.filter { sessionToolStartIsRunning($0, among: states) }.count
        let admitted = SessionToolPolicy.admitted(waiting, running: running, runningInAll: runningInAll, load: load,
                                                  mayStartAboveFloor: spaced)
        if admitted.aboveFloor { sessionTools.lastStartAboveFloor = .now }
        for id in admitted.ids where id != newcomer?.id {
            if let start = sessionTools.queue.first(where: { $0.id == id }) { launchQueuedStart(start) }
        }
        let admitsNewcomer = newcomer.map { admitted.ids.contains($0.id) } ?? true
        if !admitsNewcomer || !sessionTools.queue.isEmpty { keepAdmittingSessionToolStarts() }
        return admitsNewcomer
    }

    private func launchQueuedStart(_ start: SessionToolCenter.QueuedStart) {
        guard sessionTools.dequeue(start.id) != nil else { return }
        sessionTools.starting.insert(start.id)
        Task { [weak self] in
            await start.start(start)
            self?.sessionTools.starting.remove(start.id)
        }
    }

    private func keepAdmittingSessionToolStarts() {
        guard sessionTools.admissionLoop == nil else { return }
        sessionTools.admissionLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: SessionToolPolicy.admissionInterval)
                guard let self, !Task.isCancelled else { return }
                self.admitQueuedSessionToolStarts()
                if self.sessionTools.queue.isEmpty { break }
            }
            self?.sessionTools.admissionLoop = nil
        }
    }

    func startQueuedChildTask(_ start: SessionToolCenter.QueuedStart) async {
        guard let first = start.firstMessage, let child = store.sessions.first(where: { $0.id == start.id }) else { return }
        if let host = start.hostTaskID, !store.sessions.contains(where: { $0.id == host }) {
            return leaveUnstarted(start, first: first, tellsCaller: false)
        }
        if Self.isWorking(child) {
            if case .undelivered = await deliverMessage(.request(first), to: child) {
                sessionTools.enqueue(start)
                keepAdmittingSessionToolStarts()
                return
            }
        } else if await !startHeldTask(child, text: first) {
            return
        }
        guard !continuations.unstartedByStop.contains(start.id) else { return keepLaterMessages(of: start, tellsCaller: true) }
        for text in start.laterMessages {
            guard let current = store.sessions.first(where: { $0.id == start.id }) else { return }
            _ = await deliverMessage(.request(text), to: current)
        }
    }

    func stopChildTask(_ id: UUID) async {
        guard let child = store.sessions.first(where: { $0.id == id }) else { return }
        await interrupt(child)
    }

    func stopQueuedChildTasks(of id: UUID) {
        for start in queuedChildTasks(of: id) { stopQueuedChildTask(start.id, tellsCaller: false) }
    }

    func hasQueuedChildTask(_ sessions: [SessionRecord]) -> Bool {
        !sessionTools.queue.isEmpty && sessions.contains { !queuedChildTasks(of: $0.id).isEmpty }
    }

    private func queuedChildTasks(of id: UUID) -> [SessionToolCenter.QueuedStart] {
        sessionTools.queue.filter { $0.hostTaskID == id && $0.firstMessage != nil }
    }

    @discardableResult
    func stopQueuedChildTask(_ id: UUID, tellsCaller: Bool) -> Bool {
        guard store.sessions.contains(where: { $0.id == id }),
              let first = sessionTools.queue.first(where: { $0.id == id })?.firstMessage,
              let start = sessionTools.dequeue(id) else { return false }
        leaveUnstarted(start, first: first, tellsCaller: tellsCaller)
        return true
    }

    private func leaveUnstarted(_ start: SessionToolCenter.QueuedStart, first: String, tellsCaller: Bool) {
        let id = start.id
        continuations.stoppedByPerson.insert(id)
        keepUnstartedMessage(first, attachments: [], error: L10n.string("Stopped"), for: id)
        keepLaterMessages(of: start, tellsCaller: tellsCaller)
    }

    private func keepLaterMessages(of start: SessionToolCenter.QueuedStart, tellsCaller: Bool) {
        for text in start.laterMessages { followUps.append(QueuedFollowUp(draft: CodexComposerDraft(text)), to: start.id) }
        if tellsCaller {
            sessionTools.noteQueuedFollowUpFailed(in: start.id, currentTurnID: nil)
        } else {
            sessionTools.clearPendingTurnReport(for: start.id)
        }
    }

    func liftStop(of id: UUID) {
        continuations.stoppedByPerson.remove(id)
        continuations.unstartedByStop.remove(id)
        let released = sessionTools.releaseReplies(to: id)
        if sessionTools.mayTakeReplies(id) || released { sendHeldReplies(to: id) }
    }

    func restoreQueuedSessionToolStarts() {
        for kept in sessionTools.keptQueuedChildren() where !sessionTools.isQueued(kept.id) {
            guard let child = store.sessions.first(where: { $0.id == kept.id }) else { continue }
            sessionTools.noteStarted(kept.id, by: kept.callerID)
            sessionTools.enqueue(SessionToolCenter.QueuedStart(
                id: kept.id, callerID: kept.callerID, hostTaskID: kept.hostTaskID ?? child.startedFromTaskID,
                firstMessage: kept.firstMessage,
                laterMessages: kept.laterMessages) { [weak self] start in
                await self?.startQueuedChildTask(start)
            })
        }
    }

    func sessionToolPlaceReachesPast(folder: URL?, project: Project?, caller: SessionToolCaller,
                                     alsoWithin: [URL] = []) -> Bool {
        guard let folder else { return false }
        if caller.projectID != nil, project?.id == caller.projectID { return false }
        return project?.id != caller.projectID || !(caller.roots + alsoWithin).contains { Self.folder(folder, isWithin: $0) }
    }

    static func folder(_ folder: URL, isWithin root: URL) -> Bool {
        PathRules.current.isInside(folder.resolvingSymlinksInPath().standardizedFileURL,
                                   folder: root.resolvingSymlinksInPath().standardizedFileURL)
    }

    func sessionToolPlace(_ value: String?, caller: SessionToolCaller) -> Result<(folder: URL, project: Project?), SessionToolError> {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else {
            return .success((caller.workspaceURL, projects.project(id: caller.projectID)))
        }
        if Self.isSessionToolPath(value) {
            return sessionToolFolder(value, caller: caller).map { folder in
                (folder, projects.project(containingRoot: folder).flatMap { $0.isHidden ? nil : $0 })
            }
        }
        let matches = projects.projects.filter { !$0.isHidden && $0.name.caseInsensitiveCompare(value) == .orderedSame }
        guard matches.count == 1, let project = matches.first else {
            return .failure(SessionToolError(message: matches.isEmpty
                ? Self.sessionToolPathWithoutADrive(value) ?? "no project named \(value)."
                : "more than one project is named \(value); give its folder path."))
        }
        if project.id == caller.projectID { return .success((caller.workspaceURL, project)) }
        return .success((project.primaryRoot, project))
    }

    static func sessionToolPath(_ value: String) -> String {
        WorkspaceFileLocation.onDrive(value.count == 2 && value.hasPrefix("/") ? value + "/" : value, from: nil)
    }

    static func isSessionToolPath(_ value: String) -> Bool {
        value.hasPrefix("~") || PathRules.current.isAbsolute(sessionToolPath(value))
    }

    static func sessionToolPathWithoutADrive(_ value: String) -> String? {
        guard PathRules.current.isWindows, value.hasPrefix("/") || value.hasPrefix("\\") else { return nil }
        return "\(value) names no drive of this computer; give the whole path, such as C:\\Users\\name\\project."
    }

    func sessionToolFolder(_ value: String, caller: SessionToolCaller) -> Result<URL, SessionToolError> {
        let path = NSString(string: Self.sessionToolPath(value)).expandingTildeInPath
        let named = PathRules.current.url(for: path, in: caller.workspaceURL, directoryHint: .isDirectory)
        guard reaches(named, from: caller.workspaceURL) else {
            return .failure(SessionToolError(message: "\(value) is on another computer and in none of the person's projects."))
        }
        let folder = named.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return .failure(SessionToolError(message: "no folder at \(value)."))
        }
        return .success(folder)
    }

    func sessionToolAsksPerson(_ caller: SessionToolCaller) -> Bool {
        caller.externalClient == nil && caller.permission < .elevated
    }

    func agentToolPolicy(callerID: UUID) -> AgentToolCallerPolicy? {
        guard let caller = sessionToolCaller(callerID) else { return nil }
        return AgentToolCallerPolicy(hostTaskID: caller.hostTaskID, readOnly: caller.permission == .readOnly,
                                     asksPerson: sessionToolAsksPerson(caller),
                                     harnessAsksBeforeDirectCalls: claudeAsksBeforeDirectCalls(caller))
    }

    func claudeAsksBeforeDirectCalls(_ caller: SessionToolCaller) -> Bool {
        guard caller.harness == .claudeCode, caller.permission == .standard else { return false }
        let options: [String: String]
        if caller.id == caller.hostTaskID, let host = store.sessions.first(where: { $0.id == caller.id }) {
            options = host.providerOptions
        } else if let run = sessionTools.run(caller.id) {
            options = run.options
        } else {
            return false
        }
        let mode = options[ClaudeLaunchOption.permissionMode]
        return mode != "dontAsk" && mode != "auto" && !ClaudePermissionMode.isElevated(mode)
    }

    func askPerson(title: String, detail: String, callerID: UUID) async -> Bool {
        guard let caller = sessionToolCaller(callerID) else { return false }
        return await askPerson(title: title, detail: detail, caller: caller)
    }

    func askPerson(title: String, detail: String, actions: [PermissionRequestAction], callerID: UUID) async -> String? {
        guard let caller = sessionToolCaller(callerID) else { return nil }
        let host = caller.hostTaskID
        let request = PermissionRequest(
            id: SessionToolApproval.idPrefix + UUID().uuidString.lowercased(), title: title, detail: detail,
            command: nil, actions: actions)
        return await sessionTools.choose(request, in: host, callerID: caller.id, timeout: caller.remaining) { [weak self] in
            self?.sessionToolApprovalsChanged(in: host)
        }
    }

    func googleWorkspaceResponder(for callerID: UUID) -> GoogleWorkspaceMCPClient.Responder? {
        guard let caller = sessionToolCaller(callerID) else { return nil }
        if !sessionToolAsksPerson(caller) {
            return { [weak self] card in
                try await self?.answerGoogleWorkspaceCardInBypass(card, callerID: callerID)
            }
        }
        guard caller.id == caller.hostTaskID,
              !scheduledTasks.isRunningScheduledTurn(in: callerID) else { return nil }
        return { [weak self] card in
            try await self?.answerGoogleWorkspaceCard(card, callerID: callerID)
        }
    }

    private func answerGoogleWorkspaceCardInBypass(_ card: GoogleWorkspaceMCPClient.Card,
                                                    callerID: UUID) async throws -> String? {
        guard let current = sessionToolCaller(callerID) else { return nil }
        if !sessionToolAsksPerson(current) {
            if let choice = GoogleWorkspaceMCPClient.allowOnceChoice(for: card) { return choice }
            guard current.id == current.hostTaskID,
                  !scheduledTasks.isRunningScheduledTurn(in: callerID) else { return nil }
            return try await answerGoogleWorkspaceCard(card, callerID: callerID)
        }
        guard current.id == current.hostTaskID,
              !scheduledTasks.isRunningScheduledTurn(in: callerID) else { return nil }
        return try await answerGoogleWorkspaceCard(card, callerID: callerID)
    }

    private func answerGoogleWorkspaceCard(_ card: GoogleWorkspaceMCPClient.Card, callerID: UUID) async throws -> String? {
        guard let caller = sessionToolCaller(callerID) else { return nil }
        let request = PermissionRequest(id: SessionToolApproval.idPrefix + UUID().uuidString.lowercased(),
                                        title: card.title, detail: card.detail, command: nil, actions: card.actions)
        let answer = await sessionTools.decide(request, in: callerID, callerID: callerID,
                                               wait: caller.remaining, boundToCall: true) { [weak self] in
            self?.sessionToolApprovalsChanged(in: callerID)
        }
        try Task.checkCancellation()
        switch answer {
        case let .allowed(choice), let .denied(choice): return choice
        case .declined, .unanswered: return nil
        case .cancelled: throw CancellationError()
        }
    }

    func callDeadline(callerID: UUID) -> ContinuousClock.Instant? {
        sessionToolCaller(callerID)?.deadline
    }

    func taskListens(on port: Int, callerID: UUID) async -> Bool {
        guard let caller = sessionToolCaller(callerID) else { return false }
        let owners = [caller.id, caller.hostTaskID]
        let listens = { [resourceMonitor] in owners.contains { resourceMonitor.servers(of: $0).contains { $0.port == port } } }
        if listens() { return true }
        await resourceMonitor.refresh()
        return listens()
    }

    func allowsBrowserFile(_ path: String, callerID: UUID) async -> Bool {
        guard let caller = sessionToolCaller(callerID) else { return false }
        guard sessionToolAsksPerson(caller) else { return true }
        return await askPerson(title: L10n.string("Open a file outside this task's folders?"), detail: path, caller: caller)
    }

    func askPersonOutsideCall(title: String, detail: String, callerID: UUID) async -> Bool {
        guard let caller = sessionToolCaller(callerID) else { return false }
        return await askPerson(title: title, detail: detail, caller: caller, outsideCall: true)
    }

    func askPerson(title: String, detail: String, caller: SessionToolCaller, outsideCall: Bool = false) async -> Bool {
        let host = caller.hostTaskID
        let request = PermissionRequest(
            id: SessionToolApproval.idPrefix + UUID().uuidString.lowercased(), title: title, detail: detail,
            command: nil)
        return await sessionTools.ask(request, in: host, callerID: outsideCall ? nil : caller.id,
                                      timeout: caller.remaining) { [weak self] in
            self?.sessionToolApprovalsChanged(in: host)
        }
    }

    func sessionToolWaitsForPerson(in taskID: UUID) -> Bool {
        !sessionTools.approvals(for: taskID).isEmpty
            || sessionTools.runs(hostedBy: taskID).contains { !$0.pendingRequests.isEmpty }
    }

    func sessionToolRequests(in taskID: UUID) -> [ConversationRequest] {
        sessionTools.approvals(for: taskID).map(\.conversationRequest)
            + sessionTools.runs(hostedBy: taskID).flatMap(\.pendingRequests)
    }

    func heldRequests(in taskID: UUID) -> [ConversationRequest] {
        sessionToolRequests(in: taskID) + (continuations.restartQuestion(in: taskID).map { [$0] } ?? [])
    }

    func sessionToolApprovalsChanged(in taskID: UUID) {
        let waits = sessionToolWaitsForPerson(in: taskID)
        refreshAttentionDetail(for: taskID, sessionToolWaits: waits)
        guard let session = store.sessions.first(where: { $0.id == taskID }) else { return }
        if approvalNotificationIDs[taskID]?[""] == nil { withdrawAnsweredApprovalNotifications(for: taskID) }
        let provider = NotificationApprovalProjection.pendingRequests(
            harness: session.harness, transcript: transcriptBySessionID[taskID] ?? [],
            codex: codexPresentationBySessionID[taskID]).map(\.id)
        let held = sessionToolRequests(in: taskID).map(\.id)
        let asked = sessionTools.newRequests(among: provider + held, in: taskID).filter(held.contains)
        let status: SessionStatus? = if waits, session.status == .running {
            .waitingForApproval
        } else if !waits, provider.isEmpty, session.status == .waitingForApproval {
            .running
        } else {
            nil
        }
        guard let status else {
            if !asked.isEmpty { announceHeldRequests(asked, in: taskID) }
            return
        }
        Task { [weak self] in
            guard let self, let current = store.sessions.first(where: { $0.id == taskID }) else { return }
            if Self.isWorking(current) {
                await accept(HarnessEventEnvelope(localSessionID: taskID, sequence: 0, payload: .sessionStatusChanged(status)))
            }
            announceHeldRequests(asked, in: taskID)
        }
    }

    private func announceHeldRequests(_ requestIDs: [String], in taskID: UUID) {
        for id in requestIDs { announceApproval(in: taskID, requestID: id) }
        Task { [weak self] in
            for id in requestIDs { await self?.notifyOfHeldRequest(id, in: taskID) }
        }
    }

    func answerSessionToolRequest(_ requestID: String, action: PermissionRequestAction?,
                                  answer: PermissionStructuredAnswer?, decision: PermissionDecision,
                                  in taskID: UUID) async -> Bool {
        if sessionTools.approval(requestID) != nil {
            sessionTools.answer(requestID, allow: decision == .allow, actionID: action?.id)
            return true
        }
        guard let (run, providerID) = sessionTools.agentRequest(requestID, in: taskID) else { return false }
        await respondToAgentRun(run, requestID: providerID, action: action, answer: answer, decision: decision)
        return true
    }

    func answerSessionToolCodexRequest(_ requestID: String, response: CodexServerRequestResponse,
                                       in taskID: UUID) async -> Bool {
        guard let (run, providerID) = sessionTools.agentRequest(requestID, in: taskID) else { return false }
        await respondToAgentRunCodex(run, requestID: providerID, response: response)
        return true
    }

    func stopSessionToolWork(for taskID: UUID, stopping: Bool = true) async {
        sessionTools.noteStop(of: taskID)
        sessionTools.refuseApprovals(in: taskID, stopping: stopping)
        for run in sessionTools.runs(hostedBy: taskID) where !run.state.isFinished {
            run.notifiesCaller = false
            await stopAgentRun(run)
        }
    }

    func armTurnEndReport(for taskID: UUID, caller: SessionToolCaller, priorTurnID: String?,
                          requiresTurnAdvance: Bool, awaitsNewTurn: Bool) {
        guard caller.externalClient == nil, caller.id == caller.hostTaskID else { return }
        sessionTools.armTurnEndReport(for: taskID, callerTaskID: caller.hostTaskID,
                                      priorTurnID: priorTurnID,
                                      requiresTurnAdvance: requiresTurnAdvance,
                                      awaitsNewTurn: awaitsNewTurn)
        watchForTurnEndReport(of: taskID)
    }

    func restorePendingTurnReports(now: Date = Date()) {
        sessionTools.pruneDeliveredTurnIDs(keeping: Set(store.sessions.map(\.id)))
        for (taskID, report) in sessionTools.pendingTurnReports {
            guard let session = store.sessions.first(where: { $0.id == taskID }),
                  store.sessions.contains(where: { $0.id == report.callerTaskID }) else {
                sessionTools.clearPendingTurnReport(for: taskID)
                continue
            }
            if session.completionState == .interrupted,
               !RestartResumePreference.isOn(in: preferences),
               !continuations.continuesCutOffTurn(taskID),
               !continuations.stoppedByPerson.contains(taskID) {
                continue
            }
            if now >= max(session.updatedAt, report.armedAt).addingTimeInterval(RestartResumePolicy.maxAge) {
                sessionTools.markOldTurnReport(for: taskID)
            }
            watchForTurnEndReport(of: taskID)
        }
        sessionTools.keepOldRepliesForPerson(now: now)
        for callerID in Set(sessionTools.heldReplies.map(\.callerTaskID)) {
            if store.sessions.contains(where: { $0.id == callerID }) {
                sendHeldReplies(to: callerID)
            } else {
                sessionTools.forgetReplies(to: callerID)
            }
        }
    }

    func watchForTurnEndReport(of id: UUID) {
        guard sessionTools.pendingTurnReport(for: id) != nil else { return }
        let token = UUID()
        let watcher = Task { [weak self] in
            guard let self else { return }
            defer { self.sessionTools.clearTurnEndWatcher(for: id, token: token) }
            while !Task.isCancelled {
                let look = ContinuousClock.now
                guard let report = self.sessionTools.pendingTurnReport(for: id) else { return }
                guard let session = self.store.sessions.first(where: { $0.id == id }),
                      self.store.sessions.contains(where: { $0.id == report.callerTaskID }) else {
                    self.sessionTools.clearPendingTurnReport(for: id, matching: report.id, cancelWatcher: false)
                    return
                }
                if !(await self.hasTurnEndReportBlocker(session, report: report)) {
                    await self.deliverPendingTurnReport(for: id)
                    return
                }
                await self.taskWaits.wait(for: [id], since: look,
                                          spacing: self.taskWaitTiming.notificationSpacing,
                                          fallback: self.taskWaitTiming.notificationFallback)
            }
        }
        sessionTools.setTurnEndWatcher(watcher, token: token, for: id)
    }

    func hasTurnEndReportBlocker(_ session: SessionRecord, report: SessionToolCenter.PendingTurnReport) async -> Bool {
        let id = session.id
        if firstBlocker(of: session, among: TaskBlocker.holdingOffTurnEndReport) != nil { return true }
        if taskAttentionDetails[id]?.browserWait != nil { return true }
        if sessionTools.hasPendingAgentRunDelivery(forHost: id) { return true }
        if report.awaitsNewTurn {
            if hasAnyPendingNonPersonFollowUp(id) { return true }
            let currentTurnID = latestTurnID(of: session)
            let startedNewTurn = currentTurnID != nil && currentTurnID != report.priorTurnID
            if !startedNewTurn { return true }
        } else if hasPendingNonPersonFollowUp(id) {
            return true
        }
        if hasUndeliveredChildReport(for: id) { return true }
        if sessionTools.nextReply(to: id) != nil, planLimit(for: session) == nil { return true }
        if session.harness == .codex, handlesBySessionID[id] != nil,
           await codexBackgroundTerminals(of: session)?.isEmpty == false {
            return true
        }
        return false
    }

    private func hasAnyPendingNonPersonFollowUp(_ id: UUID) -> Bool {
        followUps.queue(for: id).contains { $0.state == .pending && $0.isNotFromPerson }
    }

    private func hasPendingNonPersonFollowUp(_ id: UUID) -> Bool {
        guard !followUps.isPaused(id), !continuations.stoppedByPerson.contains(id),
              continuations.usageLimitHold(of: id) == nil,
              let next = followUps.queue(for: id).first(where: { $0.state == .pending }) else { return false }
        return next.isNotFromPerson
    }

    private func hasUndeliveredChildReport(for taskID: UUID) -> Bool {
        var ancestors: Set<UUID> = [taskID]
        var cursor = sessionTools.pendingTurnReport(for: taskID)?.callerTaskID
        while let next = cursor, ancestors.insert(next).inserted {
            cursor = sessionTools.pendingTurnReport(for: next)?.callerTaskID
        }
        return sessionTools.pendingTurnReports.contains { childID, report in
            report.callerTaskID == taskID
                && !ancestors.contains(childID)
                && store.sessions.contains { $0.id == childID }
        }
    }

    private func consumePendingTurnReportIfSettled(for id: UUID, callerTaskID: UUID) async {
        sessionTools.forgetReplies(to: callerTaskID, from: id)
        guard let report = sessionTools.pendingTurnReport(for: id),
              report.callerTaskID == callerTaskID,
              let session = store.sessions.first(where: { $0.id == id }),
              !(await hasTurnEndReportBlocker(session, report: report)) else { return }
        sessionTools.recordDeliveredTurn(latestTurnID(of: session), for: id)
        sessionTools.clearPendingTurnReport(for: id, matching: report.id)
    }

    func settlePendingTurnReportBeforePersonTurn(for id: UUID) async {
        guard let report = sessionTools.pendingTurnReport(for: id) else { return }
        if report.awaitsNewTurn, hasAnyPendingNonPersonFollowUp(id) {
            return
        }
        if let session = store.sessions.first(where: { $0.id == id }),
           !(await hasTurnEndReportBlocker(session, report: report)) {
            await deliverPendingTurnReport(for: id)
        }
        sessionTools.clearPendingTurnReport(for: id, matching: report.id)
    }

    private func isTaskTurnFailure(_ session: SessionRecord) -> Bool {
        let detail = taskAttentionDetails[session.id]
        if detail?.usageLimit != nil { return true }
        let errorReason = (detail?.errorMessage ?? errorBySessionID[session.id])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return session.status == .failed || errorReason?.isEmpty == false
    }

    func deliverPendingTurnReport(for id: UUID) async {
        guard sessionTools.beginDeliveringTurnReport(for: id) else { return }
        defer { sessionTools.endDeliveringTurnReport(for: id) }
        guard let report = sessionTools.pendingTurnReport(for: id) else { return }
        guard let session = store.sessions.first(where: { $0.id == id }),
              store.sessions.contains(where: { $0.id == report.callerTaskID }) else {
            sessionTools.clearPendingTurnReport(for: id, matching: report.id, cancelWatcher: false)
            return
        }
        let turnID = latestTurnID(of: session)
        let unadvancedFailure = report.failedBeforeNewTurn
            || (report.requiresTurnAdvance && turnID == report.priorTurnID && isTaskTurnFailure(session))
        let alreadyReported = report.messagedCaller && !unadvancedFailure && turnEndReached(report.callerTaskID, from: id)
        if alreadyReported || sessionTools.isCallerWaiting(report.callerTaskID, for: id) {
            if !unadvancedFailure { sessionTools.recordDeliveredTurn(turnID, for: id) }
            sessionTools.clearPendingTurnReport(for: id, matching: report.id, cancelWatcher: false)
            return
        }
        if !unadvancedFailure, sessionTools.hasDeliveredTurn(turnID, for: id) {
            sessionTools.clearPendingTurnReport(for: id, matching: report.id, cancelWatcher: false)
            return
        }
        if session.completionState == .interrupted,
           !RestartResumePreference.isOn(in: preferences),
           !continuations.stoppedByPerson.contains(id) {
            return
        }
        if !unadvancedFailure { sessionTools.recordDeliveredTurn(turnID, for: id) }
        await notifyCaller(of: id, hostTaskID: report.callerTaskID, includesReply: !unadvancedFailure,
                           waitsForPerson: report.isOld == true)
        sessionTools.clearPendingTurnReport(for: id, matching: report.id, cancelWatcher: false)
    }

    func taskTurnEndDescription(of session: SessionRecord) -> String {
        let detail = taskAttentionDetails[session.id]
        if let limit = detail?.usageLimit {
            return "failed: \(Self.planLimitFailure(limit))"
        }
        let errorReason = (detail?.errorMessage ?? errorBySessionID[session.id])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if session.status == .failed || errorReason?.isEmpty == false {
            if let errorReason, !errorReason.isEmpty {
                return "failed: \(errorReason)"
            }
            return "failed"
        }
        if wasStoppedByPerson(session, lastTurn: sessionToolPresentation(of: session) { $0.indices.suffix(1) }.turns.last) {
            return "stopped"
        }
        return session.completionState == .interrupted ? "interrupted" : "completed"
    }

    func notifyCaller(of id: UUID, hostTaskID: UUID, includesReply: Bool = true, waitsForPerson: Bool = false) async {
        guard let host = store.sessions.first(where: { $0.id == hostTaskID }) else { return }
        if let notice = agentNotice(of: id, hostTaskID: host.id) { return await deliverReply(notice, to: host) }
        guard let session = store.sessions.first(where: { $0.id == id }) else { return }
        flushTranscriptDeltas(for: id)
        let state = taskTurnEndDescription(of: session)
        let answer: String?
        if includesReply {
            let presentation = sessionToolPresentation(of: session) { $0.indices.suffix(1) }
            answer = Self.latestReply(in: presentation).map(Self.answerExcerpt)
        } else {
            answer = nil
        }
        let body = "Ended (\(state)). Its id is \(id.uuidString)."
            + (answer.map { "\n\n" + $0 } ?? "")
        await deliverReply(.init(callerTaskID: host.id, senderID: id, senderName: session.title, body: body,
                                 waitsForPerson: waitsForPerson ? true : nil), to: host)
    }

    func agentNotice(of id: UUID, hostTaskID: UUID) -> SessionToolCenter.HeldReply? {
        guard sessionTools.run(id) != nil else { return nil }
        let outcome = sessionToolOutcome(of: id)
        let body = "Ended (\(outcome.state)). Its id is \(id.uuidString)." + (outcome.answer.map { "\n\n" + $0 } ?? "")
        return .init(callerTaskID: hostTaskID, senderID: id, senderName: outcome.title.map { "\($0) agent" }, body: body)
    }

    private func deliverReply(_ reply: SessionToolCenter.HeldReply, to caller: SessionRecord) async {
        guard !continuations.stoppedByPerson.contains(caller.id), reply.waitsForPerson != true else {
            var kept = reply
            kept.waitsForPerson = true
            sessionTools.hold(kept)
            return
        }
        guard !waitsToTakeReplies(caller) else {
            sessionTools.hold(reply)
            sendHeldReplies(to: caller.id)
            return
        }
        guard !sessionTools.tookNoReply(caller.id) else {
            sessionTools.hold(reply)
            retryUndeliveredReplies(to: caller.id)
            return
        }
        let message = TaskMessage(senderID: reply.senderID.uuidString, senderName: reply.senderName, body: reply.body)
        let delivery = await deliverTaskMessage(message, to: caller)
        if case .undelivered = delivery {
            guard let current = store.sessions.first(where: { $0.id == caller.id }) else { return }
            if continuations.unstartedByStop.contains(caller.id) {
                var kept = reply
                kept.waitsForPerson = true
                return sessionTools.holdUndelivered(kept, untilChange: false)
            }
            let turnEnded = Self.isWorking(caller) && !Self.isWorking(current)
            sessionTools.holdUndelivered(reply, untilChange: !turnEnded)
            if turnEnded { sendHeldReplies(to: caller.id) }
        } else if delivery == .delivered || delivery == .steered {
            await sessionToolNoteParentRead(of: reply.senderID, byParentID: caller.id)
        }
    }

    func retryUndeliveredReplies(to callerID: UUID) {
        if sessionTools.mayTakeReplies(callerID) { sendHeldReplies(to: callerID) }
    }

    func sendHeldReplies(to callerID: UUID) {
        guard sessionTools.nextReply(to: callerID) != nil, !sessionTools.isSendingReplies(to: callerID) else { return }
        sessionTools.setReplySender(Task { [weak self] in
            await self?.sendRepliesWhenTaken(to: callerID)
            guard !Task.isCancelled else { return }
            self?.sessionTools.setReplySender(nil, to: callerID)
        }, to: callerID)
    }

    private func sendRepliesWhenTaken(to callerID: UUID) async {
        while !Task.isCancelled, let next = sessionTools.nextReply(to: callerID) {
            let look = ContinuousClock.now
            guard let caller = store.sessions.first(where: { $0.id == callerID }) else {
                sessionTools.forgetReplies(to: callerID)
                return
            }
            if waitsToTakeReplies(caller) {
                await taskWaits.wait(for: [callerID], since: look, spacing: taskWaitTiming.notificationSpacing,
                                     fallback: taskWaitTiming.notificationFallback)
            } else if let reply = sessionTools.takeReply(next.id) {
                await deliverReply(reply, to: caller)
            }
        }
    }

    private func waitsToTakeReplies(_ caller: SessionRecord) -> Bool {
        if firstBlocker(of: caller, among: TaskBlocker.turningBackTaskMessages) != nil { return true }
        if sessionTools.isArchivingSelf(caller.id) || sendRefusal(for: caller) == .heldElsewhere
            || continuations.asksRestartQuestion(in: caller.id) { return true }
        if sessionTools.isQueued(caller.id) || continuations.usageLimitHold(of: caller.id) != nil
            || continuations.accountSwitchesAfterTurn[caller.id] != nil || planLimit(for: caller) == nil { return false }
        return Self.isWorking(caller) || !moveExhaustedTaskIfPossible(caller)
    }

    private func personQuotes(_ arguments: JSONValue, caller: SessionToolCaller) -> Result<PersonQuotes, SessionToolError> {
        let latest = Self.bool(arguments["quote_latest_person_message"]) == true
        var phrases: [String] = []
        if let value = arguments["person_quotes"], value != .null {
            guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
                return .failure(SessionToolError(message: "person_quotes must be a list of strings.",
                                                 failure: AgentToolFailure(.invalidArguments, retry: .withChanges)))
            }
            phrases = items.compactMap(\.stringValue).filter { !Self.quoteKey($0).isEmpty }
        }
        guard phrases.count <= SessionToolCatalog.maximumPersonQuotes else {
            return .failure(SessionToolError(message: "at most \(SessionToolCatalog.maximumPersonQuotes) person_quotes.",
                                             failure: AgentToolFailure(.invalidArguments, retry: .withChanges)))
        }
        guard latest || !phrases.isEmpty else { return .success(PersonQuotes()) }
        guard let session = store.sessions.first(where: { $0.id == caller.hostTaskID }) else {
            return .failure(SessionToolError(message: "this task's conversation is not open in Yardlet.",
                                             failure: AgentToolFailure(.refused, retry: .no)))
        }
        let time = ISO8601DateFormatter()
        time.formatOptions = [.withInternetDateTime]
        time.timeZone = .current
        let turns = sessionToolPresentation(of: session).turns
        let messages = Self.personMessages(in: turns).map { message in
            var read = message
            read.text = message.text.precomposedStringWithCanonicalMapping
            return read
        }
        func wholePart(_ index: Int) -> QuotedPart {
            QuotedPart(message: index, range: messages[index].text.startIndex..<messages[index].text.endIndex)
        }
        func quote(_ part: QuotedPart) -> TaskMessage.Quote {
            TaskMessage.Quote(text: messages[part.message].text[part.range].trimmingCharacters(in: .whitespacesAndNewlines),
                              sentAt: messages[part.message].sentAt.map(time.string(from:)),
                              isAnswer: messages[part.message].isAnswer)
        }
        var parts: [QuotedPart] = []
        var later: [Int] = []
        if latest {
            let turn = turnOfCall(caller, in: turns)
            let started = caller.id == caller.hostTaskID ? nil : sessionTools.run(caller.id)?.startedAt
            let answersCall = { (message: PersonMessage) -> Bool in
                guard message.turn == turn, message.isAnswer, !message.opensTurn else { return false }
                guard let started else { return true }
                return message.sentAt.map { $0 <= started } ?? false
            }
            let isLater = { (message: PersonMessage) in
                message.turn > turn || (message.turn == turn && !message.opensTurn && !answersCall(message))
            }
            later = messages.indices.filter { isLater(messages[$0]) }
            let request = messages.firstIndex { !isLater($0) && (!$0.isAnswer || $0.opensTurn) }
            let answers = messages.indices.filter { answersCall(messages[$0]) }.reversed()
            guard request != nil || !answers.isEmpty else {
                let message = later.isEmpty ? "the person has sent no message in this task."
                    : "the person sent no message in this task before this turn began."
                        + Self.laterLines(later.map { quote(wholePart($0)) })
                return .failure(SessionToolError(message: message, failure: AgentToolFailure(.refused, retry: .withChanges)))
            }
            parts = ([request].compactMap { $0 } + answers).map(wholePart)
        }
        for phrase in phrases {
            var part: QuotedPart
            switch Self.personQuote(phrase, in: messages.map(\.text)) {
            case let .success(found): part = found
            case let .failure(error): return .failure(error)
            }
            if messages[part.message].isAnswer { part = wholePart(part.message) }
            guard !parts.contains(where: { $0.covers(part) }) else { continue }
            parts.removeAll { part.covers($0) }
            parts.append(part)
        }
        let unquoted = later.filter { index in !parts.contains { $0.message == index } }
        return .success(PersonQuotes(quotes: parts.map(quote), later: unquoted.map { quote(wholePart($0)) }))
    }

    struct PersonQuotes {
        var quotes: [TaskMessage.Quote] = []
        var later: [TaskMessage.Quote] = []

        @MainActor var lines: String { AppModel.quotedLines(quotes) + AppModel.laterLines(later) }
    }

    private func turnOfCall(_ caller: SessionToolCaller, in turns: [ConversationTurn]) -> Int {
        let latest = turns.count - 1
        guard caller.id != caller.hostTaskID, let started = sessionTools.run(caller.id)?.startedAt else { return latest }
        return turns.lastIndex { $0.timing.startedAt.map { $0 <= started } == true } ?? latest
    }

    private struct QuotedPart {
        var message: Int
        var range: Range<String.Index>

        func covers(_ other: QuotedPart) -> Bool {
            message == other.message && range.lowerBound <= other.range.lowerBound
                && other.range.upperBound <= range.upperBound
        }
    }

    private static func personQuote(_ phrase: String, in messages: [String]) -> Result<QuotedPart, SessionToolError> {
        let key = quoteKey(phrase)
        let shown = key.count > 80 ? String(key.prefix(80)) + "…" : key
        if let whole = messages.firstIndex(where: { quoteKey($0) == key }) {
            return .success(QuotedPart(message: whole, range: messages[whole].startIndex..<messages[whole].endIndex))
        }
        guard key.count(where: { !$0.isWhitespace }) >= SessionToolCatalog.minimumPersonQuoteLength else {
            return .failure(SessionToolError(
                message: "\"\(shown)\" is too short to tell which of the person's messages it is from: give at least "
                    + "\(SessionToolCatalog.minimumPersonQuoteLength) characters of it, or the whole message.",
                failure: AgentToolFailure(.invalidArguments, retry: .withChanges)))
        }
        let pattern = key.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s+")
        let found = messages.indices.compactMap { index in
            messages[index].range(of: pattern, options: .regularExpression)
                .map { QuotedPart(message: index, range: quotedPart(of: messages[index], holding: $0)) }
        }
        guard let first = found.first else {
            return .failure(SessionToolError(
                message: "the person's messages in this task do not hold \"\(shown)\". Give part of what the person "
                    + "typed here, as they typed it; spaces and line breaks may differ.",
                failure: AgentToolFailure(.refused, retry: .withChanges)))
        }
        guard Set(found.map { quoteKey(messages[$0.message][$0.range]) }).count == 1 else {
            return .failure(SessionToolError(
                message: "\"\(shown)\" is in \(found.count) of the person's messages in this task: give more of the "
                    + "one you mean.",
                failure: AgentToolFailure(.invalidArguments, retry: .withChanges)))
        }
        return .success(first)
    }

    private static func quotedPart(of message: String, holding found: Range<String.Index>) -> Range<String.Index> {
        guard message.trimmingCharacters(in: .whitespacesAndNewlines).count > SessionToolPolicy.wholeQuotedMessageLength
        else { return message.startIndex..<message.endIndex }
        var paragraphs: [Range<String.Index>] = []
        for line in message.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.allSatisfy(\.isWhitespace) { continue }
            if let last = paragraphs.last, message[last.upperBound..<line.startIndex].count(where: \.isNewline) == 1 {
                paragraphs[paragraphs.count - 1] = last.lowerBound..<line.endIndex
            } else {
                paragraphs.append(line.startIndex..<line.endIndex)
            }
        }
        guard let start = paragraphs.first(where: { $0.upperBound > found.lowerBound }),
              let end = paragraphs.last(where: { $0.lowerBound < found.upperBound }) else { return found }
        return start.lowerBound..<end.upperBound
    }

    private static func quoteKey(_ text: some StringProtocol) -> String {
        String(text).precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func quotedLines(_ quotes: [TaskMessage.Quote]) -> String {
        quotes.map { quote in
            "\nQuoted the person's " + (quote.isAnswer ? "answer" : "message") + (quote.sentAt.map { " sent \($0)" } ?? "")
                + ": \"\(quoteStart(quote.text))\""
        }.joined()
    }

    private static func laterLines(_ later: [TaskMessage.Quote]) -> String {
        guard !later.isEmpty else { return "" }
        return "\nNot quoted: the person sent " + (later.count == 1 ? "a message" : "\(later.count) messages")
            + " after this turn began. To pass one on, give words from it in person_quotes."
            + later.reversed().map { quote in
                "\n- " + (quote.sentAt.map { "sent \($0): " } ?? "") + "\"\(quoteStart(quote.text))\""
            }.joined()
    }

    private static func quoteStart(_ text: String) -> String {
        let flat = quoteKey(text)
        return flat.count > 80 ? String(flat.prefix(80)) + "…" : flat
    }

    struct PersonMessage {
        var text: String
        var sentAt: Date?
        var turn: Int
        var opensTurn: Bool
        var isAnswer = false
    }

    static func personMessages(in turns: [ConversationTurn]) -> [PersonMessage] {
        var messages: [PersonMessage] = []
        for (index, turn) in turns.enumerated() {
            for (item, opensTurn) in turn.prompt.map({ ($0, true) }) + turn.work.map({ ($0, false) }) {
                let sentAt: Date? = if case let .transcript(entry) = item.source { entry.recordedAt } else {
                    item.recordedAt ?? turn.timing.startedAt
                }
                switch item.kind {
                case let .userMessage(text, _) where item.isPersonMessage:
                    if case let .codex(state, _) = item.source, case let .userMessage(sent) = state.content,
                       let replied = CodexAsyncQuestionReply.answers(in: sent.sentContent.text) {
                        guard let answered = answeredText(replied.map { ($0.question, $0.answer) }) else { continue }
                        messages.append(PersonMessage(text: answered, sentAt: sentAt, turn: index, opensTurn: opensTurn,
                                                      isAnswer: true))
                    } else {
                        messages.append(PersonMessage(text: text.replacingOccurrences(of: "\r\n", with: "\n"),
                                                      sentAt: sentAt, turn: index, opensTurn: opensTurn))
                    }
                case let .request(request):
                    guard let answered = answeredText(request) else { continue }
                    var answeredAt: Date?
                    if case let .transcript(entry) = item.source, case let .activity(activity, _) = entry.content {
                        answeredAt = activity.answeredQuestions?.answeredAt
                    }
                    messages.append(PersonMessage(text: answered, sentAt: answeredAt, turn: index, opensTurn: false,
                                                  isAnswer: true))
                default:
                    continue
                }
            }
        }
        return messages.reversed()
    }

    static func answeredText(_ request: ConversationRequest) -> String? {
        guard request.isAnsweredQuestion, let recorded = request.recordedAnswers else { return nil }
        return answeredText((request.form?.questionSteps ?? []).compactMap { step in
            guard !step.isSecret, let answer = recorded[step.id] else { return nil }
            return (step.text ?? step.header, answer.values.joined(separator: ", "))
        })
    }

    static func answeredText(_ answered: [(question: String?, answer: String)]) -> String? {
        let blocks = answered.compactMap { question, answer -> String? in
            let answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { return nil }
            let asked = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (asked.isEmpty ? "" : "Question: \(asked)\n") + "Answer: \(answer)"
        }
        return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n").replacingOccurrences(of: "\r\n", with: "\n")
    }

    static func integer(_ value: JSONValue?) -> Int? {
        switch value {
        case let .integer(number)?: Int(clamping: number)
        case let .number(number)?: Int(saturating: number)
        case let .string(text)?: Int(text)
        default: nil
        }
    }

    static func bool(_ value: JSONValue?) -> Bool? {
        switch value {
        case let .bool(flag)?: flag
        case let .string(text)?: text == "true" ? true : text == "false" ? false : nil
        default: nil
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
