import Foundation
import YardletAgentTools

// The session tools (`SessionToolCatalog`, docs/AGENT_BROWSER_TOOLS.md, "Session tools"): an agent reads the person's other
// tasks, messages one, waits for one, creates a child task, runs a prompt as a subagent on a
// harness, archives tasks, or adds, hides or shows a project (`AppModel+ProjectTools`). Every call comes
// from one task's harness through the Yardlet MCP server and is answered here, through the same paths
// the window uses: a message goes the composer's way, a child task the new-task screen's, an archive
// and an added or hidden project the sidebar's, an approval the request card's. Nothing is pushed into a turn the agent did not ask for; the one message Yardlet
// sends on its own is the end of a child or subagent the agent asked to be told about.

/// Who made a session tool call: a task, or a subagent `run_agent` started (whose approvals and
/// card belong to the task that hosts it).
struct SessionToolCaller: Equatable {
    let id: UUID
    let hostTaskID: UUID
    let harness: HarnessKind
    let workspaceURL: URL
    let roots: [URL]
    let projectID: UUID?
    let title: String
    /// How many subagents down from its task the caller is: 0 for a task, 1 for a subagent a task
    /// started, and so on (`AgentRun.depth`). Where the task sits in the sidebar is
    /// `AppModel.sessionToolDepth(of:)`.
    let agentDepth: Int
    /// What the caller may do without asking; a subagent it starts gets no more.
    let permission: TaskPermissionLevel
    /// When the call must have answered, below the caller harness's own limit on one MCP call
    /// (`SessionToolPolicy.waitCeiling`): every wait in the call, the person's approval included,
    /// shares it, and a call a script makes shares the script's (`ApprovalWait.callStarted`).
    let deadline: ContinuousClock.Instant

    /// What is left of the call's time.
    var remaining: Duration {
        max(.zero, deadline - ContinuousClock.now)
    }
}

/// What a session tool call would start, which `AppModel.sessionToolSpawnRefusal` weighs.
enum SessionToolStart {
    /// A subagent (`run_agent`), one below the caller.
    case agent
    /// A task (`create_task`, or a schedule's new-task runs) under this task, or at the top level (nil).
    case task(under: UUID?)
}

/// What became of a message `send_message_to_task` delivered.
enum TaskMessageDelivery: Equatable {
    /// An idle task started a turn on it.
    case delivered
    /// A running task gets it in its turn: Claude Code reads it at its next step, Codex as a steer.
    case steered
    /// It waits behind the task's running turn (a harness that takes nothing while its turn runs).
    case queued
    /// The task waits for room to start; it follows the task's first message.
    case afterStart
    /// A usage limit stopped the task, which continues once it resets at this time; the message goes
    /// after that continue (`TaskContinuationCoordinator.usageLimitHold`).
    case afterReset(Date)
    /// The task waits to move to another account; the message goes after the move, or once the move
    /// is cancelled or given up (`TaskContinuationCoordinator.holdUntilAccountMoves`).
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

    /// The processes under which Yardlet's tool server for a task or subagent runs, whose descendants
    /// alone may call with its token (`AgentToolBroker.callerProcessCheck`): its own Claude Code process
    /// (with the task's terminals), the Codex App Servers that run Codex threads, or Yardlet itself for a
    /// harness whose one shared process Yardlet does not track. Nil for an ID that is no task or subagent
    /// here (a stand-in in QA), which the token alone admits; empty while the task has no process, so
    /// nothing may call for it then.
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

    /// How deep a task sits in the sidebar's families: how many tasks are above it along its parents
    /// (`SessionRecord.parentTaskID`), 0 at the top level. Where it sits counts, not who started it, so a
    /// move in the sidebar, `create_task`'s `topLevel` or `parent_task_id` and a schedule's placement each
    /// set it. As the sidebar nests a task (`SidebarProjection.nest`), an archived task above it is passed
    /// over and not counted (`SessionStore.archivedParentIDs`), and a parent that is gone leaves it at the
    /// top level. Unlike the sidebar's drawing it does not stop at `SidebarProjection.deepestNesting`, and a
    /// parent the sidebar lists apart (pinned, in a split view, in another project) still counts.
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

    /// A task's permission level as the composer shows it now (`TaskPermissionLevel`).
    func sessionToolPermission(of session: SessionRecord) -> TaskPermissionLevel {
        TaskPermissionLevel.level(of: session)
    }

    // MARK: - list_tasks

    private func listTasks(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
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
            let neighbors = Set(splits.split(containing: caller.hostTaskID)?.sessionIDs ?? [])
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
        // Another project's tasks are listed once the person allows it, as a message into one is sent.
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

    /// `older_than`: a date-time, or a day, which starts at midnight in the person's time zone.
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

    /// The tasks the window shows now: the selected task, or every pane of the split view on screen.
    func sessionToolOnScreenIDs() -> Set<UUID> {
        var ids = Set(splits.activeSplit?.sessionIDs ?? [])
        if let selected = store.selectedSessionID { ids.insert(selected) }
        return ids
    }

    // MARK: - read_task

    private func readTask(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        guard let reference = arguments["task_id"]?.stringValue?.trimmingCharacters(in: .whitespaces),
              !reference.isEmpty else { return .error("task_id is required.") }
        let resolved: ResolvedReadTask
        switch await sessionToolTaskForRead(reference, caller: caller) {
        case let .success(found): resolved = found
        case let .failure(error): return error.result("Not read")
        }
        var session = resolved.session
        if let reason = await sessionToolReadApproval(of: [session], caller: caller) {
            return .failure("Not read: \(reason)", .refused, retry: .no)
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
            // A task nothing has opened since Yardlet started reads its saved history first; no turn starts.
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
        let neighbors = Set(splits.split(containing: caller.hostTaskID)?.sessionIDs ?? [])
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
        var head = SessionToolText.json(ReadTaskDetails(
            task: details, folder: session.workspaceURL.path(percentEncoded: false),
            createdAt: SessionToolText.iso(session.createdAt),
            archivedAt: archivedRecord?.archivedAt.map(SessionToolText.iso),
            childTaskIds: children.isEmpty ? nil : children,
            queuedMessages: isArchived ? 0 : followUps.queue(for: session.id).count,
            servers: servers.isEmpty ? nil : servers,
            subagents: subagents.isEmpty ? nil : subagents,
            account: accountAssignments.assignment(for: session.id)?.toolLine))
        head += "\n\nShowing \(conversation.shownTurns) of \(conversation.totalTurns) loaded turns."
        if let next = conversation.cursor { head += " Pass cursor \"\(next)\" for earlier turns." }
        head += " " + SessionToolText.untrustedNote
        let body = conversation.text.isEmpty ? emptyBody : conversation.text
        // The latest page holds the latest turn's result.
        if !isArchived, cursor == nil, conversation.shownTurns > 0 { await sessionToolNoteParentRead(of: id, by: caller) }
        return .text(head + "\n\n" + body)
    }

    private struct ReadTaskDetails: Encodable {
        var task: SessionToolText.TaskEntry
        var folder: String
        var createdAt: String
        var archivedAt: String?
        var childTaskIds: [String]?
        var queuedMessages: Int
        /// The servers the task's processes listen on now, as its header shows them.
        var servers: [Server]?
        /// The `run_agent` subagents whose requests this task's conversation shows, while they last: one
        /// that waits for the person waits on a card in this task.
        var subagents: [Subagent]?
        /// The account an agent's start put it on, and why.
        var account: String?

        struct Server: Encodable {
            var url: String
            var process: String
        }

        struct Subagent: Encodable {
            var agentId: String
            var harness: String
            var state: String
            /// What each of its cards asks, while it waits for the person.
            var asks: [String]?
        }
    }

    /// Reads an archived task's saved conversation through `ArchivedTaskReading` without unarchiving,
    /// attaching, starting a turn or mutating any per-task state; loads earlier history pages only when
    /// needed to satisfy `turns` or `cursor`.
    private func readArchivedTaskForSessionTool(_ record: ArchivedSessionRecord, turns: Int,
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

    /// The page of an archived task's read-only conversation `read_task` reads, with only the turns on it projected.
    private func sessionToolConversation(of reading: ArchivedTaskReading, turns: Int, cursor: String?) -> SessionToolText.Conversation? {
        let presentation = sessionToolPresentation(
            for: reading.session, codexState: reading.codexState, transcript: reading.transcript, status: .ready
        ) { ids in
            SessionToolText.shownTurns(ids: ids, turns: turns, cursor: cursor) ?? 0..<0
        }
        return SessionToolText.conversation(presentation, workspaceURL: reading.session.workspaceURL, turns: turns, cursor: cursor)
    }

    /// The page of the task's conversation `read_task` reads (`SessionToolText.conversation`), with
    /// only the turns on it projected.
    func sessionToolConversation(of session: SessionRecord, turns: Int, cursor: String?) -> SessionToolText.Conversation? {
        let presentation = sessionToolPresentation(of: session) { ids in
            SessionToolText.shownTurns(ids: ids, turns: turns, cursor: cursor) ?? 0..<0
        }
        return SessionToolText.conversation(presentation, workspaceURL: session.workspaceURL, turns: turns, cursor: cursor)
    }

    /// The conversation the task's timeline draws: the Codex thread once it has turns, else the
    /// shared transcript, as the phone remote reads it. Only the turns `reading` picks from all the
    /// turns' IDs are projected; the others are their IDs alone. A tool that reads the end of a long
    /// conversation then costs the turns it reads, not the whole history with every file change's
    /// diff.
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
            return CodexConversationProjection.presentation(state, workspaceURL: session.workspaceURL,
                                                            historySelection: nil) { inputs in
                project(ids: (0..<inputs.count).map(inputs.id(at:))) { CodexConversationProjection.turn(inputs.input(at: $0)) }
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

    /// The turns the task's timeline draws, as `sessionToolPresentation(of:reading:)` reads them, each
    /// projected when it is read: a rule that reads the latest turns of a long conversation costs those
    /// turns, not the whole history.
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

    // MARK: - send_message_to_task

    private func sendMessageToTask(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        // Whether the caller's latest message reached its parent is this call's to say.
        sessionTools.reportedToParent.remove(caller.id)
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
        let sender = TaskMessage(senderID: caller.hostTaskID.uuidString, senderName: caller.title, body: message,
                                 quotes: quoted.quotes)
        let title = target.title.isEmpty ? "" : " (\(target.title))"
        let delivery = await deliverTaskMessage(sender, to: target)
        if delivery == .delivered || delivery == .steered,
           store.sessions.first(where: { $0.id == caller.id })?.parentTaskID == target.id {
            sessionTools.reportedToParent.insert(caller.id)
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

    /// How a message from the caller reaches past what goes without asking.
    enum TaskMessageReach {
        /// Another project's task.
        case otherProject
        /// A task that runs without asking, while the caller asks.
        case raisesPermission
    }

    /// Whether a message into `target` needs the person: nil when it goes without asking (the
    /// caller's own project or split, or a caller that runs without asking).
    func sessionToolMessageReach(to target: SessionRecord, caller: SessionToolCaller) -> TaskMessageReach? {
        let raisesPermission = sessionToolPermission(of: target) == .elevated && caller.permission < .elevated
        guard sessionToolIsPastProject(target, caller: caller) || raisesPermission, sessionToolAsksPerson(caller)
        else { return nil }
        return raisesPermission ? .raisesPermission : .otherProject
    }

    /// Whether `target` is past the caller's own project: neither in it nor beside the caller in a split view.
    func sessionToolIsPastProject(_ target: SessionRecord, caller: SessionToolCaller) -> Bool {
        let neighbors = SessionToolPolicy.splitNeighborsShareProject
            && splits.split(containing: caller.hostTaskID)?.sessionIDs.contains(target.id) == true
        let sameProject = caller.projectID != nil && project(for: target)?.id == caller.projectID
        return !sameProject && !neighbors
    }

    /// Whether reading `target` reaches past the caller's own project (`sessionToolIsPastProject`); the caller's own
    /// task is its own to read.
    func sessionToolReadsPastProject(_ target: SessionRecord, caller: SessionToolCaller) -> Bool {
        target.id != caller.hostTaskID && sessionToolIsPastProject(target, caller: caller)
    }

    /// Asks the person before the caller reads tasks past its own project (`read_task`, `wait_tasks`), on the card a
    /// message into one asks on: one card for the call, a line for each task. Nil when it may read; otherwise why not.
    private func sessionToolReadApproval(of targets: [SessionRecord], caller: SessionToolCaller) async -> String? {
        let outside = targets.filter { sessionToolReadsPastProject($0, caller: caller) }
        guard !outside.isEmpty, sessionToolAsksPerson(caller) else { return nil }
        let title = outside.count == 1 ? L10n.string("Read another project's task") : L10n.string("Read other projects' tasks")
        let detail = outside.map { sessionToolCardLine(to: $0, caller: caller) }.joined(separator: "\n")
        let allowed = await askPerson(title: title, detail: detail, caller: caller)
        return allowed ? nil : "the person did not approve reading another project's task."
    }

    /// Asks the person when a message reaches past what goes without asking. Nil when it may go;
    /// otherwise why not.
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

    /// A card's lines for a message: from whom to which task, in which project, then the message.
    func sessionToolMessageDetail(to target: SessionRecord, _ message: String, caller: SessionToolCaller) -> String {
        sessionToolCardLine(to: target, caller: caller) + "\n\n" + Self.cardPreview(message)
    }

    /// A card's line for a call from the caller into a task: from whom to which task, in which project.
    func sessionToolCardLine(to target: SessionRecord, caller: SessionToolCaller) -> String {
        L10n.format("%@ → %@", caller.title, target.title) + (project(for: target).map { " · \($0.name)" } ?? "")
    }

    /// A message or prompt on a card: its first 600 characters, and "…" when there is more.
    static func cardPreview(_ text: String) -> String {
        String(text.prefix(600)) + (text.count > 600 ? "…" : "")
    }

    /// Delivers a message to a task the way the composer sends one, with the task's own model,
    /// permissions and account: an idle task starts a turn, and a running one gets it in that turn,
    /// as the composer's Steer sends one (Claude Code reads it at its next step, Codex `turn/steer`),
    /// so a task that waits on another hears from it without ending its turn first. A harness that
    /// takes nothing while its turn runs gets it once the turn ends.
    func deliverTaskMessage(_ message: TaskMessage, to target: SessionRecord) async -> TaskMessageDelivery {
        await deliverMessage(to: target) { message.text(for: $0) }
    }

    /// Delivers `text`, written for the task as it stands now, the way `deliverTaskMessage` does.
    func deliverMessage(to target: SessionRecord, text: (SessionRecord) -> String) async -> TaskMessageDelivery {
        guard let target = store.sessions.first(where: { $0.id == target.id }) else {
            return .undelivered("that task no longer exists.")
        }
        if let reason = firstBlocker(of: target, among: TaskBlocker.turningBackTaskMessages)?.turnsBackTaskMessage {
            return .undelivered(reason)
        }
        switch sendRefusal(for: target) {
        case .heldElsewhere?: return .undelivered("another app holds that task's conversation.")
        case .folderMissing?: return .undelivered("that task's folder no longer exists.")
        case nil: break
        }
        if sessionTools.isArchivingSelf(target.id) {
            return .undelivered("that task is archiving itself; its conversation is ending.")
        }
        let text = text(target)
        // A child task that waits for room gets it after its first message, when it starts.
        if sessionTools.appendMessage(text, toQueued: target.id) { return .afterStart }
        if let resetsAt = continuations.holdUntilUsageLimitResets(HarnessUserInput(text: text), for: target.id) {
            return .afterReset(resetsAt)
        }
        let isRunning = target.status == .running || target.status == .waitingForApproval
        if !isRunning, continuations.holdUntilAccountMoves(HarnessUserInput(text: text), for: target.id) {
            return .afterAccountMove
        }
        let previousError = errorBySessionID[target.id]
        let steers = FollowUpPolicy(harness: target.harness)?.steers == true
        if target.harness == .codex {
            await submitCodex(CodexComposerDraft(inputs: [.text(text)]), action: isRunning ? .steer : .automatic,
                              to: target)
        } else if isRunning {
            guard FollowUpPolicy(harness: target.harness) != nil else {
                return .undelivered("that task is working and its harness takes no queued messages; send it when "
                    + "the turn ends.")
            }
            await submitFollowUp(HarnessUserInput(text: text), action: steers ? .steer : .queue, to: target)
        } else {
            await send(HarnessUserInput(text: text), to: target)
        }
        if let error = errorBySessionID[target.id], error != previousError { return .undelivered(error) }
        guard isRunning else { return .delivered }
        return steers ? .steered : .queued
    }

    // MARK: - wait_tasks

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
                // Another task's subagent is read as that task is: one of another project asks first, and one whose
                // task is gone is not read.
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
        // A subagent that ends while this call waits is in its answer, so no message tells of it again.
        let runs = ids.compactMap { sessionTools.run($0) }
        for run in runs { run.waitingCalls += 1 }
        _ = await waitForAny(ids, timeout: min(requested, caller.remaining))
        let states = ids.map { sessionToolOutcome(of: $0) }
        for run in runs { run.waitingCalls -= 1 }
        for (id, state) in zip(ids, states) where state.kind == "task" && state.ended && state.answer != nil {
            await sessionToolNoteParentRead(of: id, by: caller)
        }
        return .text(SessionToolText.json(states))
    }

    // MARK: - Results a parent read

    /// The caller read a finished result of a child task of its own, for the person: attention no
    /// longer counts it (`SessionRecord.isParentRead`). Only the task's own parent counts, not a
    /// subagent it runs or a task further up; a turn still running, a failure, a plan limit or a
    /// request stays the person's.
    func sessionToolNoteParentRead(of id: UUID, by caller: SessionToolCaller) async {
        guard let child = store.sessions.first(where: { $0.id == id }), child.parentTaskID == caller.id,
              child.hasUnreadUpdate, !child.isParentRead,
              TaskAttentionProjection.endedWithResult(child, detail: taskAttentionDetails[id]) else { return }
        await store.markParentRead(id: id)
    }

    /// Whether the result a turn of the task ends with is one its parent already has: the turn's last
    /// tool call sent the parent a message the parent took (`SessionToolCenter.reportedToParent`), and
    /// the turn left nothing else for the person. A task that sent its parent nothing is one lookup.
    func turnEndReachedParent(_ id: UUID) -> Bool {
        guard sessionTools.reportedToParent.contains(id), (taskAttentionDetails[id] ?? .none).leavesOnlyAResult
        else { return false }
        return latestTurnEndsWithSessionToolCall(SessionToolCatalog.sendMessageToTask, in: id)
    }

    struct SessionToolOutcome: Encodable, Equatable {
        var id: String
        var kind: String
        var title: String?
        /// A task's link for a reply (`SessionToolText.link`); a subagent has none.
        var link: String?
        var state: String
        var ended: Bool
        var answer: String?
        /// While a subagent waits for the person: the task whose conversation shows its cards, as a link
        /// (`agentRunApprovalPlace`), and what each card asks.
        var approvalIn: String?
        var asks: [String]?
    }

    /// Where a task or a subagent stands, and its latest answer.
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
        return SessionToolOutcome(
            id: id.uuidString, kind: "task", title: session.title,
            link: SessionToolText.link(title: session.title, taskID: id), state: SessionToolText.stateWord(state),
            ended: !Self.isWorking(session),
            // A turn that still works has not answered yet; one that waits for the person has, for now.
            answer: session.status == .running ? nil : Self.latestAnswer(in: presentation).map(Self.answerExcerpt))
    }

    /// The longest a call from this harness waits (`SessionToolPolicy.waitCeiling`); tests shorten it.
    func sessionToolWaitCeiling(for harness: HarnessKind) -> Duration {
        sessionTools.waitCeilingOverride ?? SessionToolPolicy.waitCeiling(for: harness)
    }

    static func isWorking(_ session: SessionRecord) -> Bool {
        session.status == .running || session.status == .waitingForApproval
    }

    /// What the latest turn answered (`ConversationTurnLayout.answerText`).
    static func latestAnswer(in presentation: ConversationPresentation) -> String? {
        presentation.turns.last.flatMap { ConversationTurnLayout.answerText($0.work + $0.answers) }
    }

    static func answerExcerpt(_ text: String) -> String {
        text.count > 8_000 ? String(text.prefix(8_000)) + "\n[cut at 8000 characters; read_task reads more]" : text
    }

    /// Waits until one of the ids ends its turn or waits for the person, or the timeout passes.
    /// True when one did. It looks again when one of them may have (`AppModel.taskMayHaveSettled`).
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

    /// A wait ends for a task that waits for the person too: it has done what it can for now.
    private func sessionToolTargetSettled(_ id: UUID) -> Bool {
        if let run = sessionTools.run(id) { return run.state.isFinished || run.state == .waitingForApproval }
        guard let session = store.sessions.first(where: { $0.id == id }) else { return true }
        return session.status == .waitingForApproval
            || firstBlocker(of: session, among: TaskBlocker.keepingTaskAtWork) == nil
    }

    // MARK: - create_task

    private func createChildTask(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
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
        // A read-only caller's child reads only too (`sessionToolInheritedOptions`), so it starts only on a
        // harness Yardlet can start that way, as `run_agent` has it.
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
            // A chat's own new folder, as New Task's "No project" makes one (`ChatWorkspaces.makeFolder`).
            // It reaches no project, so it asks no one.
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
                                     place.project?.name ?? place.folder.path(percentEncoded: false))
                + "\n\n" + Self.cardPreview(prompt)
            guard await askPerson(title: L10n.string("Create a task in another project"), detail: detail,
                                  caller: caller) else {
                return .failure("Not created: the person did not approve a task in another project.", .refused, retry: .no)
            }
        }
        // In the caller's own place, a task the person moved to Chats starts its child there too.
        let besideMovedChat = !chat && place.project == nil && place.folder == caller.workspaceURL
            && store.sessions.first { $0.id == caller.hostTaskID }?.isMovedToChats == true
        // The task is made with its first message held, so it can wait for room in the sidebar.
        let child = await createSession(
            harness: harness, workspaceURL: place.folder, runtimeExecutableURL: runtime,
            title: SessionTitleProjection.provisionalTitle(from: prompt), initialPrompt: prompt,
            connection: account.connection, projectID: place.project?.id,
            providerOptions: options, selectsSession: false, parentTaskID: parentTaskID,
            holdsInitialPrompt: true, isMovedToChats: besideMovedChat)
        guard let child else {
            // A chat that never came to exist takes its still empty folder with it, as New Task's does.
            if chat, (try? FileManager.default.contentsOfDirectory(atPath: place.folder.path(percentEncoded: false)))?
                .isEmpty == true {
                try? FileManager.default.removeItem(at: place.folder)
            }
            return .error("Not created: \(bootstrapError ?? "Yardlet could not start the task.")")
        }
        sessionTools.noteMadeTask(child.id)
        sessionTools.noteStarted(child.id, by: caller.id)
        accountAssignments.record(account.assignment, for: child.id)
        let first = TaskMessage(senderID: caller.hostTaskID.uuidString, senderName: caller.title, body: prompt,
                                relation: .parent, quotes: quoted.quotes).text(in: .yardlet)
        let wait = Self.bool(arguments["wait"]) == true
        let notifies = Self.bool(arguments["notify"]) == true
        guard admitSessionToolStart(child.id, callerID: caller.id) else {
            sessionTools.enqueue(SessionToolCenter.QueuedStart(
                id: child.id, callerID: caller.id, firstMessage: first) { [weak self] start in
                await self?.startQueuedChildTask(start)
            })
            if notifies { watchForNotification(child.id, caller: caller) }
            let queued = "Queued task \(child.id.uuidString) (\(child.title)), \(createdTaskPlacement(parentTaskID, caller: caller)); it starts when "
                + "there is room. wait_tasks with this id waits for it." + quoted.lines + "\n"
                + Self.createdTaskLinkLine(child) + account.toolLines
            guard wait else { return .text(queued) }
            let ended = await waitForAny([child.id], timeout: caller.remaining)
            return createdChildResult(child.id, ended: ended, quoted: quoted, account: account)
        }
        sessionTools.starting.insert(child.id)
        await startHeldTask(child, text: first)
        sessionTools.starting.remove(child.id)
        if let error = errorBySessionID[child.id] {
            return .error("Created task \(child.id.uuidString), but its first message failed: \(error)")
        }
        if notifies { watchForNotification(child.id, caller: caller) }
        guard wait else {
            return .text("Created task \(child.id.uuidString) (\(child.title)), \(createdTaskPlacement(parentTaskID, caller: caller)); its first "
                + "turn is running. wait_tasks or read_task show its answer." + quoted.lines + "\n"
                + Self.createdTaskLinkLine(child)
                + account.toolLines)
        }
        let ended = await waitForAny([child.id], timeout: caller.remaining)
        return createdChildResult(child.id, ended: ended, quoted: quoted, account: account)
    }

    /// Where `create_task` nests the new task: under the caller, under the open task `parent_task_id`
    /// names, or under none with `topLevel`, as New Task starts one.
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

    /// The new task's link, on a line of its own, in what `create_task` answers without `wait`.
    private static func createdTaskLinkLine(_ task: SessionRecord) -> String {
        "Link: " + SessionToolText.link(title: task.title, taskID: task.id) + "\n"
    }

    /// What `create_task` with `wait` answers: the child's state and latest answer, and that it goes
    /// on when the call's time ran out first.
    private func createdChildResult(_ id: UUID, ended: Bool, quoted: PersonQuotes, account: AccountStart) -> AgentToolResult {
        let note = ended ? "" : sessionTools.isQueued(id)
            ? " It is queued and starts when there is room; wait_tasks with this id waits for it."
            : " It is still running; wait_tasks with this id waits again."
        return .text("Created task \(id.uuidString).\(note)\(quoted.lines)\n\(account.toolLines)\n"
            + SessionToolText.json(sessionToolOutcome(of: id)))
    }

    // MARK: - archive_task

    /// Archives the tasks the person approves, on one card for all of them, through the sidebar's
    /// own path (`archive(_:)`): the provider session where the provider keeps one, then the index,
    /// then a worktree no task uses any more. Each task is answered on its own. The caller's own
    /// task ("self", or its id) is archived as the Claude app's `archive_session` archives "self":
    /// this result goes back first, and the task is archived once its harness has it and its turn
    /// has stopped (`archiveSelfAfterResult`), with the child tasks that go with it
    /// (`sessionToolSelfArchiveCascade`).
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
        // The harness's record of its session tool calls before this one answers: archiving this
        // task waits until the record has this call's result.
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
            // The child tasks that go with this task are on the card too, unless asked for by id.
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
                // A task may have started a turn, or gone, while the card waited.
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
                        // Only the children the card named go with it; one that joined since stays.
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
                // An empty batch would still clear the window's worktree notice.
                for outcome in approved.isEmpty ? [] : await archive(approved) {
                    guard let index = results.firstIndex(where: { $0.taskId == outcome.sessionID.uuidString }) else { continue }
                    results[index].archived = outcome.failure == nil
                    results[index].reason = outcome.failure
                    results[index].worktree = outcome.worktreeNotice
                }
                if archivingSelf, let selfIndex {
                    // A child asked for by id was archived above, on its own.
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
        // What calling again can do for each task left as it was: a task that works, waits or changes
        // stops doing so by itself; what is the person's, or a subagent's place, does not change by asking.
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
        /// The child tasks archived with this task.
        var alsoArchived: [ChildTaskResult]?
        /// The child tasks this task's archive leaves in the sidebar, at its top level.
        var keptChildTasks: [ChildTaskResult]?
        var note: String?
    }

    private struct ArchivedTaskResult: Encodable {
        var taskId: String
        var title: String?
        var archived = false
        /// Why it was not archived.
        var reason: String?
        /// What became of its worktree, when archiving kept it or could not remove it.
        var worktree: String?
        /// What calling again can do for a task it did not archive (`AgentToolFailure.Retry`).
        var retry: AgentToolFailure.Retry?
    }

    /// The refusals asking again does not change: the person's draft, and a subagent's or an archive's own place.
    static let lastingArchiveRefusals: Set<String> = [unsentDraftRefusal, subagentArchivesHostRefusal, alreadyArchivingSelf]
    static let unsentDraftRefusal = "the person has an unsent draft in it."
    static let subagentArchivesHostRefusal = "a subagent cannot archive the task it runs in."
    static let alreadyArchivingSelf = "this task is already being archived."

    private struct ChildTaskResult: Encodable {
        var taskId: String
        var title: String
        /// Why it stays, when something in it would be lost.
        var reason: String?
    }

    /// Why `archive_task` leaves a task as it is, or nil: what holds it back (`archiveRefusal(for:)`).
    /// The caller's own task answers `sessionToolSelfArchiveRefusal` instead. `sessionToolArchiveCheck`
    /// adds what only the provider can list.
    func sessionToolArchiveRefusal(_ session: SessionRecord, caller: SessionToolCaller) -> String? {
        if session.id == caller.hostTaskID { return sessionToolSelfArchiveRefusal(session, caller: caller) }
        return archiveRefusal(for: session)
    }

    /// Why archiving a task now would cut its work short or lose what the person has not sent, or nil:
    /// it works or waits for the person, work it started runs on after its turn (closing the session
    /// would end it; the Claude app holds `archive_session` for another session's background task too,
    /// 4.29.0 `agentArchiveHoldFor`), it is changing, or it holds the person's unsent draft, which
    /// archiving would drop. `archive_task` refuses another task for these, and "Archive N tasks with
    /// merged pull requests…" leaves such a task out (`isArchiveHeld(_:)`).
    func archiveRefusal(for session: SessionRecord) -> String? {
        if let request = TaskAttentionProjection.waitingRequest(of: session, detail: taskAttentionDetails[session.id]) {
            return request == .input ? "it waits for the person's answer." : "it waits for the person's approval."
        }
        if sessionToolWaitsForPerson(in: session.id) { return "it waits for the person's approval." }
        if taskAttentionDetails[session.id]?.browserWait != nil { return "a tab of its browser waits for the person." }
        if sessionTools.isQueued(session.id) { return "it is queued and has not started." }
        if Self.isWorking(session) { return "it is running." }
        // Archiving would drop them: they are sent next, or wait for the person's Resume or Retry.
        if !followUps.queue(for: session.id).isEmpty { return "messages wait in its queue." }
        if shellBusySessionIDs.contains(session.id) { return "a command it started is still running." }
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

    // MARK: - archive_task "self"

    /// Why `archive_task` leaves the caller's own task as it is, or nil. The turn that asks is the
    /// task's own, so it does not hold the archive back, as the Claude app leaves the calling turn
    /// out of what holds back `archive_session` "self" (3.1623.3 `agentArchiveHoldFor`,
    /// `beyondOwnTurn`); what the stop or the archive would lose does: a request waiting for the
    /// person, a subagent or a command it started, messages waiting behind the turn, a change in
    /// progress, or the person's unsent draft. A subagent cannot archive the task it runs in.
    func sessionToolSelfArchiveRefusal(_ session: SessionRecord, caller: SessionToolCaller) -> String? {
        if caller.id != caller.hostTaskID { return Self.subagentArchivesHostRefusal }
        if let request = taskAttentionDetails[session.id]?.pendingRequest {
            return request == .input ? "it waits for the person's answer." : "it waits for the person's approval."
        }
        if sessionTools.runs(hostedBy: session.id).contains(where: { !$0.state.isFinished }) {
            return "a subagent it started is still running."
        }
        if shellBusySessionIDs.contains(session.id) { return "a command it started is still running." }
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

    /// The provider's background work its conversation shows running (Claude Code's background
    /// commands and agents), which closing the session would end.
    func sessionToolHasBackgroundTasks(_ taskID: UUID) -> Bool {
        !BackgroundTasksProjection(entries: transcriptBySessionID[taskID] ?? []).rows.isEmpty
    }

    /// Why `archive_task` leaves a task as it is, or nil: its refusal (`sessionToolArchiveRefusal`),
    /// or a Codex thread's background terminals, which `thread/archive` ends and only the thread's
    /// App Server lists.
    func sessionToolArchiveCheck(_ session: SessionRecord, caller: SessionToolCaller) async -> String? {
        if let refusal = sessionToolArchiveRefusal(session, caller: caller) { return refusal }
        if await codexBackgroundTerminals(of: session)?.isEmpty == false {
            return "a background terminal it started is still running."
        }
        return nil
    }

    /// Whether the caller's own task may be archived now, and with which child tasks: its refusal
    /// (`sessionToolArchiveCheck`), or a child that holds the archive back.
    func sessionToolSelfArchiveCheck(caller: SessionToolCaller) async -> (String?, SelfArchiveCascade) {
        guard let task = store.sessions.first(where: { $0.id == caller.hostTaskID }) else {
            return ("that task is no longer listed.", SelfArchiveCascade())
        }
        if let refusal = await sessionToolArchiveCheck(task, caller: caller) { return (refusal, SelfArchiveCascade()) }
        let cascade = await sessionToolSelfArchiveCascade(of: task, caller: caller)
        return (cascade.hold, cascade)
    }

    /// The child tasks that go with the caller's own task when it is archived, and those that stay.
    struct SelfArchiveCascade {
        var with: [SessionRecord] = []
        var kept: [(task: SessionRecord, reason: String?)] = []
        /// Why a child that would go with it holds the archive back.
        var hold: String?
    }

    /// The task's child tasks (`create_task`'s) as the Claude app's side sessions go with an archived
    /// session (3.1623.3 `archiveCascadeOf` → `sideSessionGoesWithParent`): a child goes with its
    /// parent when it works in the parent's folder or worktree, or when it has settled (nothing holds
    /// it back from `archive_task`, it is not pinned, and its own children in its folder have
    /// settled too); its children follow it the same way. One that would go with it but still
    /// works, or is pinned, holds the archive back, as the Claude app holds it for a side session
    /// that shares the worktree; any other stays in the sidebar, at the top level once its parent is
    /// archived. The Claude app also keeps a side session with an open pull request of its own,
    /// which Yardlet does not know for a task nobody opened.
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

    /// The tasks `create_task` started from the task, as long as the person has not placed them
    /// elsewhere (`SessionRecord.startedFromTaskID`), as a session the person detached in the Claude
    /// app does not go with its parent either.
    func sessionToolChildTasks(of taskID: UUID) -> [SessionRecord] {
        store.sessions.filter { $0.startedFromTaskID == taskID && sessionTools.madeTask($0.id) }
    }

    /// Whether a child task nothing holds back from `archive_task` has settled: it is not pinned, and
    /// its own children in its folder have settled too.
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

    /// The same folder, or the same Yardlet worktree.
    func sessionToolSharesPlace(_ child: SessionRecord, with parent: SessionRecord) -> Bool {
        if child.workspaceURL.standardizedFileURL.pathComponents == parent.workspaceURL.standardizedFileURL.pathComponents {
            return true
        }
        let layout = worktrees.layout
        guard let worktree = layout.worktreeURL(containing: child.workspaceURL) else { return false }
        return layout.worktreeURL(containing: parent.workspaceURL) == worktree
    }

    /// One call to a Yardlet tool as the task's harness records it: the call's item, and whether the
    /// harness has its result yet.
    struct SessionToolCallRecord: Equatable {
        let id: String
        let hasResult: Bool
    }

    /// The task's calls to one of Yardlet's tools, in its harness's own record: Codex's `mcpToolCall`
    /// items for the `yardlet` server, completed at `item/completed`; Claude Code's
    /// `mcp__yardlet__<tool>` calls, completed by their `tool_result`, and another harness's call by
    /// the names `ConversationAgentRunProjection` reads.
    func sessionToolCallRecords(named tool: String, in taskID: UUID) -> [SessionToolCallRecord] {
        if let turns = codexPresentationBySessionID[taskID]?.thread?.turns, !turns.isEmpty {
            return turns.flatMap(\.items).compactMap { item in
                guard case let .mcpToolCall(call) = item.content, call.server == AgentToolEnvironment.serverName,
                      call.tool == tool else { return nil }
                return SessionToolCallRecord(id: item.id, hasResult: item.lifecycle == .completed || call.status != "inProgress")
            }
        }
        return (transcriptBySessionID[taskID] ?? []).compactMap { entry in
            guard case let .activity(activity, state) = entry.content, Self.isSessionToolCall(activity, named: tool)
            else { return nil }
            return SessionToolCallRecord(id: activity.id, hasResult: state != .running)
        }
    }

    /// Whether a transcript's tool call is one to Yardlet's `tool`: Claude Code's `mcp__yardlet__<tool>`,
    /// Antigravity's `mcp_yardlet_<hex>_<tool>` (in its kind, or its title `Run mcp_yardlet_<hex>_<tool>`),
    /// or another harness's by the names `ConversationAgentRunProjection` reads.
    static func isSessionToolCall(_ activity: HarnessActivity, named tool: String) -> Bool {
        let names: Set<String> = ["mcp__\(AgentToolEnvironment.serverName)__\(tool)", tool]
        return [activity.kind, activity.title].contains {
            names.contains($0) || $0.hasSuffix(": \(tool)")
                || ConnectorToolLabels.yardletToolName(fromHarnessTool: $0) == tool
        }
    }

    /// Whether the latest turn's last tool call is one to Yardlet's `tool`, in the record
    /// `sessionToolCallRecords` reads: messages, thinking and plans after it leave it the last, any
    /// other call does not. Only the latest turn is read, from its end.
    func latestTurnEndsWithSessionToolCall(_ tool: String, in taskID: UUID) -> Bool {
        if let turns = codexPresentationBySessionID[taskID]?.thread?.turns, let turn = turns.last {
            for item in turn.items.reversed() {
                switch item.content {
                case .userMessage, .hookPrompt, .agentMessage, .plan, .reasoning, .contextCompaction, .notice: continue
                case let .mcpToolCall(call): return call.server == AgentToolEnvironment.serverName && call.tool == tool
                default: return false
                }
            }
            return false
        }
        for entry in (transcriptBySessionID[taskID] ?? []).reversed() {
            if case let .activity(activity, _) = entry.content { return Self.isSessionToolCall(activity, named: tool) }
            if entry.opensTurn { return false }
        }
        return false
    }

    /// Archives the caller's own task after `archive_task` answered, in the order that leaves the
    /// provider's record whole. First the harness has the call's result: Claude Code prints the
    /// `tool_result` message, Codex completes the `mcpToolCall` item (its rollout has the output).
    /// Stopping sooner would record the call as cut off instead of answered. Then the turn stops as
    /// Stop stops it (`interrupt(_:)`: Claude Code's `interrupt` control request, which still ends
    /// the turn with a result; Codex's `turn/interrupt`, which ends it `interrupted` and records
    /// `turn_aborted`), before the next answer would start. Once that turn has ended, the task is
    /// archived through the sidebar's path with the children that go with it: Codex's
    /// `thread/archive` (which shuts a loaded thread down and moves its rollout), then the index, the
    /// session's process and a worktree no task uses. Claude Code 2.1.291 writes its transcript
    /// through a queue it drains every 100 ms and before it prints a turn's `result`
    /// (`flushBeforeResult`), so the stopped turn is on disk when its result arrives, although
    /// closing the session kills the CLI before its exit flush could run. The Claude app instead
    /// archives on the tick after the result and closes the session's process at once (3.1623.3
    /// `setImmediate` → `completeAgentArchive` → `teardownQuery` → `query.close()`), without waiting
    /// for the harness to record the result or a stop. Anything the stop or the archive would lose
    /// that arrives meanwhile (a draft, a queued message, a new turn) keeps the task, and the task
    /// says so.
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
            if Self.isWorking(task) {
                await self.interrupt(task)
                // A turn that ended and started again is the person's next message.
                let ended = await self.waitForTurnToEnd(taskID, timeout: stopWait)
                guard let current = self.store.sessions.first(where: { $0.id == taskID }) else { return }
                if ended, Self.isWorking(current) { return self.keepAfterSelfArchive(taskID) }
            }
            guard let task = self.store.sessions.first(where: { $0.id == taskID }) else { return }
            guard await self.sessionToolArchiveCheck(task, caller: caller) == nil else {
                return self.keepAfterSelfArchive(taskID)
            }
            // A child that started working or got a draft meanwhile stays.
            var joining: [SessionRecord] = []
            for child in children.compactMap({ id in self.store.sessions.first { $0.id == id } }) {
                if await self.sessionToolArchiveCheck(child, caller: caller) == nil { joining.append(child) }
            }
            await self.archive([task] + joining)
        }
    }

    /// Waits until the task's harness has the result of the session tool call that was in flight
    /// when `before` was read: a call that had no result then has one now. A call Yardlet never saw
    /// the harness start gets a shorter wait, and the turn's end ends the wait.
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

    /// Waits for the task's turn to end; false when it still works at the timeout.
    func waitForTurnToEnd(_ taskID: UUID, timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while true {
            guard let task = store.sessions.first(where: { $0.id == taskID }), Self.isWorking(task) else { return true }
            guard clock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The task changed while it stopped to be archived, so it stays, and its conversation says why.
    private func keepAfterSelfArchive(_ taskID: UUID) {
        reportTaskError(L10n.string("This task was not archived: something in it changed while it stopped."), in: taskID)
    }

    // MARK: - Shared checks

    struct SessionToolError: LocalizedError {
        let message: String
        /// What went wrong and what calling again can do, for the agent; nil leaves the message as it is.
        var failure: AgentToolFailure?
        var errorDescription: String? { message }

        /// The call's answer: what it did not do ("Not sent"), then why; without it, the reason alone.
        func result(_ outcome: String? = nil) -> AgentToolResult {
            let text = outcome.map { "\($0): \(message)" } ?? message.prefix(1).uppercased() + message.dropFirst()
            return failure.map { .failure(text, $0) } ?? .error(text)
        }
    }

    private enum ResolvedReadTask {
        case active(SessionRecord)
        case archived(ArchivedSessionRecord)

        var session: SessionRecord {
            switch self {
            case let .active(session): session
            case let .archived(record): record.session
            }
        }
    }

    /// Resolves `task_id` for read-only `read_task`: returns either an open task or an archived task
    /// (loaded from the index without starting any turn), and reports every other kind of reference
    /// the same way `sessionToolTask` does.
    private func sessionToolTaskForRead(_ reference: String, caller: SessionToolCaller) async -> Result<ResolvedReadTask, SessionToolError> {
        let reference = reference.trimmingCharacters(in: .whitespaces)
        let id = reference == SessionToolCatalog.selfReference ? caller.hostTaskID : UUID(uuidString: reference)
        guard let id else {
            return .failure(await sessionToolUnreadTaskReference(reference, caller: caller, allowsArchived: true))
        }
        if let task = store.sessions.first(where: { $0.id == id }) { return .success(.active(task)) }
        if store.archivedSessions == nil { try? await store.loadArchivedSessions() }
        if let archived = store.archivedSessions?.first(where: { $0.id == id }) {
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

    /// The open task a session tool's `task_id` names, or why it names none, read the same way for every
    /// tool: "self" is the calling task, and a reference that is no task id, an archived task, a subagent's
    /// id and an id Yardlet has no task for are told apart. Yardlet takes a task id only whole; a shortened
    /// one that begins one task's id is answered with that task's whole id. Reading the archived tasks starts
    /// no turn.
    func sessionToolTask(_ reference: String, caller: SessionToolCaller) async -> Result<SessionRecord, SessionToolError> {
        let reference = reference.trimmingCharacters(in: .whitespaces)
        let id = reference == SessionToolCatalog.selfReference ? caller.hostTaskID : UUID(uuidString: reference)
        guard let id else { return .failure(await sessionToolUnreadTaskReference(reference, caller: caller)) }
        if let task = store.sessions.first(where: { $0.id == id }) { return .success(task) }
        if store.archivedSessions == nil { try? await store.loadArchivedSessions() }
        if let archived = store.archivedSessions?.first(where: { $0.id == id }) {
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

    /// Why a reference that is no task id names no task: a task suggestion's id from spawn_task, a task id
    /// cut short (as an agent may write one in prose), or anything else.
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
            let open = store.sessions.filter { $0.id.uuidString.hasPrefix(start) }
            let archived = (store.archivedSessions ?? []).map(\.session).filter { $0.id.uuidString.hasPrefix(start) }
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

    /// The harnesses a session tool can start a task or subagent on: the built-in ones with a runtime
    /// chosen in Yardlet, in the catalog's order.
    var sessionToolHarnesses: [HarnessKind] {
        HarnessCatalog.builtIns.map(\.id).filter { runtimeSelections.selectedURL(for: $0) != nil }
    }

    /// What a refused harness argument says next, so the agent's next call names one that runs here
    /// rather than taking the refusal for the list.
    private var sessionToolHarnessChoices: String {
        let setUp = sessionToolHarnesses
        let others = HarnessCatalog.builtIns.map(\.id).filter { !setUp.contains($0) }
        var text = setUp.isEmpty ? "No harness is set up in Yardlet."
            : "Harness ids set up in Yardlet: " + setUp.map { "\($0.rawValue) (\($0.displayName))" }
                .joined(separator: ", ") + "."
        if !others.isEmpty { text += " Not set up: " + others.map(\.rawValue).joined(separator: ", ") + "." }
        return text + " list_accounts with an id shows its accounts and whether each is signed in."
    }

    /// What a child or subagent on the caller's own harness starts with: the caller's model, effort
    /// and permission mode as its task keeps them, under what the call chose (decision of
    /// 2026-10-22: a child session inherits them unless the call says otherwise). A chosen model drops the
    /// caller's effort, which that model may not take. Another harness starts on its own defaults.
    /// What a read-only caller starts reads only, also where the caller is a read-only subagent of a
    /// task that may do more. A subagent passes on its own options, never its host task's
    /// (`sessionToolCallerOptions`).
    func sessionToolInheritedOptions(harness: HarnessKind, caller: SessionToolCaller,
                                     chosen: [String: String]) -> [String: String] {
        guard let own = sessionToolCallerOptions(caller) else { return chosen }
        let readOnly = caller.permission == .readOnly ? Self.permissionOptions(for: harness, level: .readOnly) : [:]
        // Another harness reads none of the caller's options, but runs as freely as the caller does,
        // in its own words: a Codex task with full access starts a Claude child that does not ask.
        guard harness == caller.harness else {
            return Self.permissionOptions(for: harness, level: caller.permission)
                .merging(readOnly) { _, new in new }.merging(chosen) { _, new in new }
        }
        return Self.inheritedOptions(own.merging(readOnly) { _, new in new }, harness: harness, chosen: chosen)
    }

    /// The options the caller itself runs with: its task's, or a subagent's own (`AgentRun.options`), which may
    /// be narrower than its host task's. Nil for a caller Yardlet no longer has.
    func sessionToolCallerOptions(_ caller: SessionToolCaller) -> [String: String]? {
        if let run = sessionTools.run(caller.id) { return run.options }
        return store.sessions.first(where: { $0.id == caller.id })?.providerOptions
    }

    /// A harness's own option for a permission level: what runs without asking (Claude Code's
    /// Bypass permissions, Codex's Full access, Antigravity's bypass) or reads only (plan mode,
    /// Codex's read-only). The standard level leaves the harness's default.
    static func permissionOptions(for harness: HarnessKind, level: TaskPermissionLevel) -> [String: String] {
        switch (harness, level) {
        case (.claudeCode, .elevated): [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.bypassPermissions]
        case (.claudeCode, .readOnly): [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.plan]
        case (.codex, .elevated): [CodexRunLocation.storageKey: CodexRunLocation.dangerFullAccess.rawValue]
        case (.codex, .readOnly): [CodexRunLocation.storageKey: CodexRunLocation.readOnly.rawValue]
        case (.antigravityCLI, .elevated): [AntigravityPermissionMode.optionID: AntigravityPermissionMode.bypass]
        case (.antigravityCLI, .readOnly): [AntigravityPermissionMode.optionID: AntigravityPermissionMode.plan]
        default: [:]
        }
    }

    /// The option key a harness's permission is kept under, where the session tools choose one.
    static func permissionKey(for harness: HarnessKind) -> String? {
        switch harness {
        case .claudeCode: ClaudeLaunchOption.permissionMode
        case .codex: CodexRunLocation.storageKey
        case .antigravityCLI: AntigravityPermissionMode.optionID
        default: nil
        }
    }

    /// The permission a call names for a new task of `harness` (`permissionMode`, in that harness's own
    /// values), as `NewTaskModelChoice.permissionMode` keeps it: nil is Codex's Ask for approval or
    /// Antigravity's Default. Refused for a value the harness does not have, and for one that does more
    /// without asking than the caller may (`scheduleModeCeiling`), which only the person chooses.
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

    /// `options` with `permission` (as `sessionToolPermission` gives it) in place of the one they held.
    static func options(_ options: [String: String], withPermission permission: String?,
                        harness: HarnessKind) -> [String: String] {
        guard let key = permissionKey(for: harness) else { return options }
        var options = options
        options[key] = permission
        // The earlier key would stand in for a mode taken away (`AntigravityPermissionMode.saved(in:)`).
        if harness == .antigravityCLI { options[StructuredHeadlessOptionID.executionMode] = nil }
        return options
    }

    static func inheritedOptions(_ parent: [String: String], harness: HarnessKind,
                                 chosen: [String: String]) -> [String: String] {
        var inherited = parent
        // Whether a session's next message is suggested is the caller's own, not a choice to pass on,
        // and a context limit is chosen for one long task, not for the tasks it starts.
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

    /// The model and effort a harness's new task keeps, under its model menu's own keys.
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

    /// Why the caller may not start this subagent or task, or nil. How many run at once is not a
    /// refusal: one beyond what fits waits for room (`admitSessionToolStart`). The two limits are
    /// `SessionToolPolicy.maximumDepth` each, counted apart: a new task goes no deeper in the sidebar
    /// (`sessionToolDepth(of:)`), whether a task or its subagent starts it; and a subagent goes no further
    /// down from its task, wherever that task sits.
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
            // An archived task above it is passed over, as the sidebar passes over it once it has the archive.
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

    // MARK: - Room to start

    /// The caller's children and subagents that run now: started, not waiting for room, not ended.
    func sessionToolRunningCount(of callerID: UUID) -> Int {
        sessionTools.started(by: callerID).filter { sessionToolStartIsRunning($0, among: nil) }.count
    }

    /// What is waiting for room and which tasks work, gathered once for a pass that counts many starts.
    private struct SessionToolStartStates {
        let queued: Set<UUID>
        let working: Set<UUID>
    }

    private func sessionToolStartStates() -> SessionToolStartStates {
        SessionToolStartStates(queued: Set(sessionTools.queue.map(\.id)),
                               working: Set(store.sessions.lazy.filter(Self.isWorking).map(\.id)))
    }

    /// `states`: what the caller already gathered, else each start is looked up on its own.
    private func sessionToolStartIsRunning(_ id: UUID, among states: SessionToolStartStates?) -> Bool {
        if states?.queued.contains(id) ?? sessionTools.isQueued(id) { return false }
        if sessionTools.starting.contains(id) { return true }
        if let run = sessionTools.run(id) { return run.state != .queued && !run.state.isFinished }
        if let states { return states.working.contains(id) }
        return store.sessions.first(where: { $0.id == id }).map(Self.isWorking) ?? false
    }

    /// Whether a new child or subagent of the caller starts now, behind what already waits: true to
    /// start it; false, and the caller queues it. Whatever else now has room starts too.
    func admitSessionToolStart(_ id: UUID, callerID: UUID) -> Bool {
        admitQueuedSessionToolStarts(newcomer: (id, callerID))
    }

    /// Starts what waits for room, in request order, as far as `SessionToolPolicy.admitted` lets it,
    /// and keeps doing so every 2 seconds while anything waits. A waiting child task the person
    /// started meanwhile is no longer waiting: its first message joins that turn now, as from its
    /// parent, where its harness takes messages while it works (else once that turn ends, in its
    /// turn). With a newcomer, true when it may start too.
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

    /// Takes one start out of the line and starts it; it counts as running while it starts.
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

    /// A waiting child task's start once there is room: its first message, then what was sent to it
    /// while it waited, in order. One the person started meanwhile gets them as messages from its
    /// parent.
    func startQueuedChildTask(_ start: SessionToolCenter.QueuedStart) async {
        guard let first = start.firstMessage, let child = store.sessions.first(where: { $0.id == start.id }) else { return }
        if Self.isWorking(child) {
            // A harness that takes nothing while it works gets it once that turn ends: it waits again.
            if case .undelivered = await deliverMessage(to: child, text: { _ in first }) {
                sessionTools.enqueue(start)
                keepAdmittingSessionToolStarts()
                return
            }
        } else if await !startHeldTask(child, text: first) {
            return
        }
        for text in start.laterMessages {
            guard let current = store.sessions.first(where: { $0.id == start.id }) else { return }
            _ = await deliverMessage(to: current) { _ in text }
        }
    }

    /// The child tasks that waited for room when Yardlet last quit wait again, in their order.
    func restoreQueuedSessionToolStarts() {
        for kept in sessionTools.keptQueuedChildren() where !sessionTools.isQueued(kept.id) {
            guard store.sessions.contains(where: { $0.id == kept.id }) else { continue }
            sessionTools.noteStarted(kept.id, by: kept.callerID)
            sessionTools.enqueue(SessionToolCenter.QueuedStart(
                id: kept.id, callerID: kept.callerID, firstMessage: kept.firstMessage,
                laterMessages: kept.laterMessages) { [weak self] start in
                await self?.startQueuedChildTask(start)
            })
        }
        admitQueuedSessionToolStarts()
    }

    /// Whether a new task in `folder` reaches past the caller: another project, or, where neither is a
    /// project, a folder outside the caller's own (and `alsoWithin`), so a chat's child cannot start anywhere
    /// without a card. A chat, with no folder, reaches nothing.
    func sessionToolPlaceReachesPast(folder: URL?, project: Project?, caller: SessionToolCaller,
                                     alsoWithin: [URL] = []) -> Bool {
        guard let folder else { return false }
        if caller.projectID != nil, project?.id == caller.projectID { return false }
        return project?.id != caller.projectID || !(caller.roots + alsoWithin).contains { Self.folder(folder, isWithin: $0) }
    }

    /// Whether `folder` is `root` or inside it, after `..` and links are resolved.
    static func folder(_ folder: URL, isWithin root: URL) -> Bool {
        PathRules.current.isInside(folder.resolvingSymlinksInPath().standardizedFileURL,
                                   folder: root.resolvingSymlinksInPath().standardizedFileURL)
    }

    /// Where a child goes: a project by name or a folder by path, else the caller's folder.
    func sessionToolPlace(_ value: String?, caller: SessionToolCaller) -> Result<(folder: URL, project: Project?), SessionToolError> {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else {
            return .success((caller.workspaceURL, projects.project(id: caller.projectID)))
        }
        if Self.isSessionToolPath(value) {
            guard let folder = Self.sessionToolFolder(value) else {
                return .failure(SessionToolError(message: "no folder at \(value)."))
            }
            // A hidden project stays hidden: its folder's child is a chat there (`AppModel.startsInChats`).
            return .success((folder, projects.project(containingRoot: folder).flatMap { $0.isHidden ? nil : $0 }))
        }
        let matches = projects.projects.filter { !$0.isHidden && $0.name.caseInsensitiveCompare(value) == .orderedSame }
        guard matches.count == 1, let project = matches.first else {
            return .failure(SessionToolError(message: matches.isEmpty
                ? "no project named \(value)." : "more than one project is named \(value); give its folder path."))
        }
        if project.id == caller.projectID { return .success((caller.workspaceURL, project)) }
        return .success((project.primaryRoot, project))
    }

    /// Whether a session tool's argument is a path rather than a name: absolute, or from `~`.
    static func isSessionToolPath(_ value: String) -> Bool {
        PathRules.current.isAbsolute(value) || value.hasPrefix("~")
    }

    /// The folder an absolute or `~` path names, if a folder is there.
    static func sessionToolFolder(_ path: String) -> URL? {
        let folder = URL(filePath: NSString(string: path).expandingTildeInPath, directoryHint: .isDirectory)
            .standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return folder
    }

    // MARK: - Approvals

    /// Whether a session tool asks the person before reaching past the caller's own project, archiving
    /// or running a subagent outside its folders. A task that runs without asking (Claude Code's Bypass
    /// permissions, Codex's Full access, Antigravity's bypass) does these without a card, as the Claude
    /// app's session tools ask "except … in bypass permissions mode (it does not ask)"; every other level
    /// asks. A message that would raise another task's permission comes only from a lower level, so it
    /// still asks. The scheduled-task tools keep their own rule (`ScheduleToolApproval`).
    func sessionToolAsksPerson(_ caller: SessionToolCaller) -> Bool {
        caller.permission < .elevated
    }

    /// Who made an agent tool call, for Yardlet's own approvals (`AgentToolBroker+Approvals`).
    func agentToolPolicy(callerID: UUID) -> AgentToolCallerPolicy? {
        guard let caller = sessionToolCaller(callerID) else { return nil }
        return AgentToolCallerPolicy(hostTaskID: caller.hostTaskID, readOnly: caller.permission == .readOnly,
                                     asksPerson: sessionToolAsksPerson(caller),
                                     harnessAsksBeforeDirectCalls: claudeAsksBeforeDirectCalls(caller))
    }

    /// Whether the caller is a Claude Code task or subagent in Default or Accept edits, whose CLI asks the person before
    /// each call of a Yardlet tool it was not told to allow (a subagent's card waits in its task's conversation); Plan
    /// reads without asking, Auto leaves it to a classifier, and Don't ask refuses without a card.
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

    /// A task that runs without asking answers Google's approval cards with Allow once automatically.
    /// An interactive task that asks the person shows the card. Scheduled runs and subagents that ask
    /// the person have no interactive responder, so their cards return nil. The responder rechecks
    /// the caller's permission when the card arrives, so a downgrade during the HTTP round trip
    /// falls back to the interactive card or cancels.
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
            // No ALLOW_ONCE: an interactive task shows the card; a schedule or subagent cancels.
            guard current.id == current.hostTaskID,
                  !scheduledTasks.isRunningScheduledTurn(in: callerID) else { return nil }
            return try await answerGoogleWorkspaceCard(card, callerID: callerID)
        }
        // Permission was lowered since the responder was created.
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

    /// Whether a process of the caller's task, or of the task a subagent runs for, listens on the port. A server the
    /// task started a moment ago may not be in the latest sample yet, so one not found is looked for once more.
    func taskListens(on port: Int, callerID: UUID) async -> Bool {
        guard let caller = sessionToolCaller(callerID) else { return false }
        let owners = [caller.id, caller.hostTaskID]
        let listens = { [resourceMonitor] in owners.contains { resourceMonitor.servers(of: $0).contains { $0.port == port } } }
        if listens() { return true }
        await resourceMonitor.refresh()
        return listens()
    }

    /// Whether a task's browser tools may open a file outside its folders, given its real path
    /// (docs/AGENT_BROWSER_TOOLS.md, `browser_navigate`): a task that runs without asking may, since its
    /// shell reads the file anyway; any other asks the person, as a session tool reaching past the task does.
    func allowsBrowserFile(_ path: String, callerID: UUID) async -> Bool {
        guard let caller = sessionToolCaller(callerID) else { return false }
        guard sessionToolAsksPerson(caller) else { return true }
        return await askPerson(title: L10n.string("Open a file outside this task's folders?"), detail: path, caller: caller)
    }

    /// Asks the person in the caller's host task, on the request card every harness draws, and
    /// waits for the answer: true to go ahead. The task waits for approval meanwhile, so its dot,
    /// notification, Dock badge and the phone remote say so.
    func askPersonOutsideCall(title: String, detail: String, callerID: UUID) async -> Bool {
        guard let caller = sessionToolCaller(callerID) else { return false }
        return await askPerson(title: title, detail: detail, caller: caller, outsideCall: true)
    }

    /// `outsideCall` puts the card up as the task's rather than the caller's (`askPersonOutsideCall`), so the end of the
    /// caller's turn leaves it (`SessionToolCenter.refuseApprovals(of:)`).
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

    /// Whether a session tool waits on the person in this task: its own approval, or a request one
    /// of its subagents waits on.
    func sessionToolWaitsForPerson(in taskID: UUID) -> Bool {
        !sessionTools.approvals(for: taskID).isEmpty
            || sessionTools.runs(hostedBy: taskID).contains { !$0.pendingRequests.isEmpty }
    }

    /// The requests the session tools wait on in a task, drawn at the end of its running turn.
    func sessionToolRequests(in taskID: UUID) -> [ConversationRequest] {
        sessionTools.approvals(for: taskID).map(\.conversationRequest)
            + sessionTools.runs(hostedBy: taskID).flatMap(\.pendingRequests)
    }

    /// The requests Yardlet itself holds in a task, which no provider runtime holds: what its session
    /// tools wait on, and a question a restart cut off (`restartQuestion(in:)`). The conversation, the
    /// rail, notifications and the phone draw them at the end of the latest turn, answered by the
    /// same routes as the provider's own.
    func heldRequests(in taskID: UUID) -> [ConversationRequest] {
        sessionToolRequests(in: taskID) + (continuations.restartQuestion(in: taskID).map { [$0] } ?? [])
    }

    /// The task's state follows what its session tools wait on, as a provider's own request moves it.
    func sessionToolApprovalsChanged(in taskID: UUID) {
        let waits = sessionToolWaitsForPerson(in: taskID)
        refreshAttentionDetail(for: taskID, sessionToolWaits: waits)
        guard let session = store.sessions.first(where: { $0.id == taskID }) else { return }
        let providerWaits = !NotificationApprovalProjection.pendingRequests(
            harness: session.harness, transcript: transcriptBySessionID[taskID] ?? [],
            codex: codexPresentationBySessionID[taskID]).isEmpty
        let status: SessionStatus? = if waits, session.status == .running {
            .waitingForApproval
        } else if !waits, !providerWaits, session.status == .waitingForApproval {
            .running
        } else {
            nil
        }
        guard let status else { return }
        Task { [weak self] in
            await self?.accept(HarnessEventEnvelope(localSessionID: taskID, sequence: 0,
                                                    payload: .sessionStatusChanged(status)))
        }
    }

    /// Answers a session tool's approval, or forwards an answer to the subagent whose request it is.
    /// False when the request is neither.
    func answerSessionToolRequest(_ requestID: String, action: PermissionRequestAction?,
                                  answer: PermissionStructuredAnswer?, decision: PermissionDecision,
                                  in taskID: UUID) async -> Bool {
        if sessionTools.approval(requestID) != nil {
            sessionTools.answer(requestID, allow: decision == .allow, actionID: action?.id)
            return true
        }
        guard let run = sessionTools.runs(hostedBy: taskID).first(where: { run in
            run.pendingRequests.contains { $0.id == requestID }
        }) else { return false }
        await respondToAgentRun(run, requestID: requestID, action: action, answer: answer, decision: decision)
        return true
    }

    func answerSessionToolCodexRequest(_ requestID: String, response: CodexServerRequestResponse,
                                       in taskID: UUID) async -> Bool {
        guard let run = sessionTools.runs(hostedBy: taskID).first(where: { run in
            run.codexState?.serverRequestsByID[requestID]?.resolution == .pending
        }) else { return false }
        await respondToAgentRunCodex(run, requestID: requestID, response: response)
        return true
    }

    /// The caller's turn stopped or the task went away: its subagents stop and what its session
    /// tools wait on is refused. They stop with it, so no message of theirs starts its turn again.
    func stopSessionToolWork(for taskID: UUID, stopping: Bool = true) async {
        sessionTools.refuseApprovals(in: taskID, stopping: stopping)
        for run in sessionTools.runs(hostedBy: taskID) where !run.state.isFinished {
            run.notifiesCaller = false
            await stopAgentRun(run)
        }
    }

    // MARK: - Notifications the agent asked for

    /// When a child task's first turn ends, its caller gets a message from it saying so, delivered
    /// as any message between tasks is. Only a task can receive one. A subagent's caller is told from
    /// where the subagent ends (`finishAgentRun`).
    func watchForNotification(_ id: UUID, caller: SessionToolCaller) {
        guard caller.id == caller.hostTaskID else { return }
        Task { [weak self] in
            guard let self else { return }
            let deadline = ContinuousClock.now + SessionToolPolicy.notificationWatchLimit
            while ContinuousClock.now < deadline {
                let look = ContinuousClock.now
                if let session = self.store.sessions.first(where: { $0.id == id }) {
                    if self.firstBlocker(of: session, among: TaskBlocker.keepingTaskAtWork) == nil { break }
                } else {
                    return
                }
                await self.taskWaits.wait(for: [id], since: look, spacing: self.taskWaitTiming.notificationSpacing,
                                          fallback: min(self.taskWaitTiming.notificationFallback, look.duration(to: deadline)))
            }
            await self.notifyCaller(of: id, hostTaskID: caller.hostTaskID)
        }
    }

    /// The message that tells a task a child or subagent it waited for has ended, from it, with where
    /// it stands and its latest answer.
    func notifyCaller(of id: UUID, hostTaskID: UUID) async {
        guard let host = store.sessions.first(where: { $0.id == hostTaskID }) else { return }
        let outcome = sessionToolOutcome(of: id)
        let name = outcome.kind == "agent"
            ? L10n.format("%@ agent", outcome.title ?? "") : (outcome.title ?? "")
        let body = "Ended (\(outcome.state)). Its id is \(id.uuidString)."
            + (outcome.answer.map { "\n\n" + $0 } ?? "")
        _ = await deliverTaskMessage(TaskMessage(senderID: id.uuidString, senderName: name, body: body), to: host)
    }

    // MARK: - The person's words

    /// The person's own words a call passes on, from the calling task's conversation, with when they
    /// sent each: their messages and their answers on question cards (`personMessages`). With
    /// `quote_latest_person_message`, the message that started the turn the call answers (`turnOfCall`),
    /// or the person's latest message before it when another task's message or a schedule started it,
    /// whole, with the answers the person gave in that turn before the call began; and for each
    /// `person_quotes` phrase the message that holds it (`personQuote`), or the whole answer. What the
    /// person sent after the turn began is not what the call answers: the latest leaves it out and the
    /// result names it, for `person_quotes`. Each part of a message goes once; an error names the first
    /// phrase that places none.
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
        // Read as Unicode composes them (NFC), which draws and compares as typed, so a phrase matches
        // however either side composed its characters.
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
            // The answers the person gave in the call's turn before the call began answer what it asked them,
            // so the call answers them as it answers the turn's request: every one for the task's own call,
            // and for a subagent's those given before it started.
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
            // The request is a message that started a turn or was sent into one, or a reply that started a turn;
            // an answer given on a card goes with its own turn.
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
            // An answer goes whole: each question with what it was answered with.
            if messages[part.message].isAnswer { part = wholePart(part.message) }
            guard !parts.contains(where: { $0.covers(part) }) else { continue }
            parts.removeAll { part.covers($0) }
            parts.append(part)
        }
        let unquoted = later.filter { index in !parts.contains { $0.message == index } }
        return .success(PersonQuotes(quotes: parts.map(quote), later: unquoted.map { quote(wholePart($0)) }))
    }

    /// The person's words a call passes on, and those it left out.
    struct PersonQuotes {
        var quotes: [TaskMessage.Quote] = []
        /// The person's messages, latest first, sent after the turn began whose request
        /// `quote_latest_person_message` passed on, and not quoted otherwise.
        var later: [TaskMessage.Quote] = []

        /// The lines a result adds for them.
        @MainActor var lines: String { AppModel.quotedLines(quotes) + AppModel.laterLines(later) }
    }

    /// The place in the host task's `turns` of the turn a call from `caller` answers: the latest, the one
    /// running, for the task itself; for a subagent, the one that was running when it started, so that a
    /// turn the person started after that is not taken for the one it answers. A subagent the turns'
    /// start times cannot place answers the latest, as its task does.
    private func turnOfCall(_ caller: SessionToolCaller, in turns: [ConversationTurn]) -> Int {
        let latest = turns.count - 1
        guard caller.id != caller.hostTaskID, let started = sessionTools.run(caller.id)?.startedAt else { return latest }
        return turns.lastIndex { $0.timing.startedAt.map { $0 <= started } == true } ?? latest
    }

    /// Part of one of the person's messages, by its place in `personMessages` (latest first).
    private struct QuotedPart {
        var message: Int
        var range: Range<String.Index>

        func covers(_ other: QuotedPart) -> Bool {
            message == other.message && range.lowerBound <= other.range.lowerBound
                && other.range.upperBound <= range.upperBound
        }
    }

    /// Where a `person_quotes` phrase comes from: the person's message that holds it (latest first), all
    /// of it, or past `wholeQuotedMessageLength` the paragraphs the phrase stands in. Whitespace and line
    /// breaks may run differently; anything else must be as the person typed it, since the point is that
    /// the words are theirs. A phrase that is a whole message is the latest such; any other must be
    /// `minimumPersonQuoteLength` long and come from one message, or from messages that read the same.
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
        // The phrase's words in order, whatever whitespace runs between them.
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

    /// The part of a person's message a quote passes on for the words at `found`: all of it, or past
    /// `wholeQuotedMessageLength` the run of paragraphs (lines between blank lines) they stand in.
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
        // The found words start and end on characters that are not whitespace, so inside paragraphs.
        guard let start = paragraphs.first(where: { $0.upperBound > found.lowerBound }),
              let end = paragraphs.last(where: { $0.lowerBound < found.upperBound }) else { return found }
        return start.lowerBound..<end.upperBound
    }

    /// Text as a quote is matched: Unicode composed (NFC), each run of whitespace and line breaks one space.
    private static func quoteKey(_ text: some StringProtocol) -> String {
        String(text).precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The lines a result adds for the person's messages and answers it passed on: how each starts and when
    /// it was sent.
    private static func quotedLines(_ quotes: [TaskMessage.Quote]) -> String {
        quotes.map { quote in
            "\nQuoted the person's " + (quote.isAnswer ? "answer" : "message") + (quote.sentAt.map { " sent \($0)" } ?? "")
                + ": \"\(quoteStart(quote.text))\""
        }.joined()
    }

    /// The lines a result adds for the person's messages after the turn began that it did not pass on,
    /// oldest first: how each starts and when it was sent, and how to pass one on.
    private static func laterLines(_ later: [TaskMessage.Quote]) -> String {
        guard !later.isEmpty else { return "" }
        return "\nNot quoted: the person sent " + (later.count == 1 ? "a message" : "\(later.count) messages")
            + " after this turn began. To pass one on, give words from it in person_quotes."
            + later.reversed().map { quote in
                "\n- " + (quote.sentAt.map { "sent \($0): " } ?? "") + "\"\(quoteStart(quote.text))\""
            }.joined()
    }

    /// How a quoted message starts, on one line: its first 80 characters.
    private static func quoteStart(_ text: String) -> String {
        let flat = quoteKey(text)
        return flat.count > 80 ? String(flat.prefix(80)) + "…" : flat
    }

    /// One of the person's messages in a conversation, or their answer on a question card (`personMessages`).
    struct PersonMessage {
        var text: String
        var sentAt: Date?
        /// Its turn's place in the conversation's turns.
        var turn: Int
        /// It is the turn's request, rather than a message the person sent into the running turn or an answer
        /// they gave in it.
        var opensTurn: Bool
        /// The person's answer to questions the agent asked them (`answeredText`), rather than words they typed.
        var isAnswer = false
    }

    /// What the person said in a conversation, latest first, with when they said it and the turn it is in:
    /// what they typed, and what they answered on a question card the agent showed them (Claude Code's
    /// `AskUserQuestion`, Codex's `item/tool/requestUserInput` and `request_user_input_async`), from the Mac,
    /// a phone or the provider's own app. Not another task's message, a background command's notice or a
    /// schedule's, and not an answer the provider's record does not hold: a question their message declined,
    /// and an approval, which an automatic reviewer may give, are no answers here.
    static func personMessages(in turns: [ConversationTurn]) -> [PersonMessage] {
        var messages: [PersonMessage] = []
        for (index, turn) in turns.enumerated() {
            for (item, opensTurn) in turn.prompt.map({ ($0, true) }) + turn.work.map({ ($0, false) }) {
                let sentAt: Date? = if case let .transcript(entry) = item.source { entry.recordedAt } else {
                    item.recordedAt ?? turn.timing.startedAt
                }
                switch item.kind {
                case let .userMessage(text, _) where item.isPersonMessage:
                    // A reply to a Codex message's questions, which the Mac's or a phone's question card wrote in the
                    // person's place; another task's message that holds one is that task's (`isPersonMessage`).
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

    /// A question card the person answered, as a quote passes it on (`answeredText(_:)`), from the answers its
    /// provider recorded; nil for anything else, or a card whose answers the record does not hold. A question
    /// that hides its answer (Codex `isSecret`) is left out.
    static func answeredText(_ request: ConversationRequest) -> String? {
        guard request.isAnsweredQuestion, let recorded = request.recordedAnswers else { return nil }
        return answeredText((request.form?.questionSteps ?? []).compactMap { step in
            guard !step.isSecret, let answer = recorded[step.id] else { return nil }
            return (step.text ?? step.header, answer.values.joined(separator: ", "))
        })
    }

    /// Each question answered, in its asker's words, over what it was answered with as the answered card reads
    /// it (the options picked, then the person's own words), a blank line between questions; nil when none was.
    static func answeredText(_ answered: [(question: String?, answer: String)]) -> String? {
        let blocks = answered.compactMap { question, answer -> String? in
            let answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { return nil }
            let asked = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (asked.isEmpty ? "" : "Question: \(asked)\n") + "Answer: \(answer)"
        }
        return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n").replacingOccurrences(of: "\r\n", with: "\n")
    }

    // MARK: - Arguments

    static func integer(_ value: JSONValue?) -> Int? {
        switch value {
        case let .integer(number)?: Int(clamping: number)
        case let .number(number)? where number.isFinite: Int(number)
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
