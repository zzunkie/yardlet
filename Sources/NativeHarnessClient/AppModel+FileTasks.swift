import Foundation

struct FileTasks: Equatable, Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        let id: UUID
        let title: String
        let harness: HarnessKind
        let at: Date
        let callID: String
    }

    var edited: [Item] = []
    var readOnly: [Item] = []

    var isEmpty: Bool { edited.isEmpty && readOnly.isEmpty }
}

struct ConversationPlaceRequest: Equatable, Sendable {
    let id = UUID()
    let callID: String
}

extension AppModel {
    func tasks(touching fileURL: URL) async -> FileTasks {
        guard let fileTaskIndex else { return FileTasks() }
        let sessions = store.sessions
        let candidates = sessions.map { session in
            FileTaskIndex.Candidate(
                id: session.id,
                folders: ([session.workspaceURL] + session.additionalRootURLs).map { $0.path(percentEncoded: false) },
                claude: session.harness == .claudeCode ? session.providerSessionID.map {
                    FileTaskIndex.ClaudeSource(reader: claudeSessionReader(for: session), sessionID: $0)
                } : nil,
                liveTouches: session.harness == .claudeCode ? [] : liveFileTouches(of: session)
            )
        }
        var knownWorktrees: [String: String] = [:]
        for session in sessions {
            guard let origin = session.originWorkspaceURL else { continue }
            knownWorktrees[FileRepositoryResolver.standardized(session.workspaceURL.path(percentEncoded: false))]
                = FileRepositoryResolver.standardized(origin.path(percentEncoded: false))
        }
        let matches = await fileTaskIndex.matches(for: fileURL.path(percentEncoded: false), among: candidates,
                                                  knownWorktrees: knownWorktrees)
        var tasks = FileTasks()
        for match in matches {
            guard let session = store.sessions.first(where: { $0.id == match.taskID }) else { continue }
            if let edit = match.marks.edit {
                tasks.edited.append(.init(id: session.id, title: session.title, harness: session.harness,
                                          at: edit.at, callID: edit.callID))
            } else if let read = match.marks.read {
                tasks.readOnly.append(.init(id: session.id, title: session.title, harness: session.harness,
                                            at: read.at, callID: read.callID))
            }
        }
        tasks.edited.sort { $0.at > $1.at }
        tasks.readOnly.sort { $0.at > $1.at }
        return tasks
    }

    private func liveFileTouches(of session: SessionRecord) -> [FileTouch] {
        if let thread = codexPresentationBySessionID[session.id]?.thread {
            return thread.turns.flatMap { turn in
                turn.items.flatMap { item -> [FileTouch] in
                    let at = item.completedAt ?? item.startedAt ?? turn.completedAt ?? turn.startedAt ?? Date()
                    switch item.content {
                    case let .fileChange(change)
                        where !["declined", "failed", "rejected"].contains(change.status.lowercased()):
                        return change.changes.compactMap { $0["path"]?.stringValue }.map {
                            FileTouch(path: Self.absolute($0, in: session.workspaceURL.path(percentEncoded: false)),
                                      kind: .edit, at: at, callID: item.id)
                        }
                    case let .commandExecution(command):
                        return command.actions.compactMap { action in
                            guard action["type"]?.stringValue == "read", let path = action["path"]?.stringValue else { return nil }
                            return FileTouch(path: Self.absolute(path, in: command.workspacePath), kind: .read,
                                             at: at, callID: item.id)
                        }
                    default:
                        return []
                    }
                }
            }
        }
        return (transcriptBySessionID[session.id] ?? []).flatMap { entry -> [FileTouch] in
            guard case let .activity(activity, .completed) = entry.content, activity.outcome == nil else { return [] }
            return activity.diffs.map { diff in
                FileTouch(path: Self.absolute(diff.path, in: session.workspaceURL.path(percentEncoded: false)),
                          kind: .edit, at: entry.recordedAt ?? session.updatedAt, callID: activity.id)
            }
        }
    }

    private static func absolute(_ path: String, in folder: String) -> String {
        PathRules.current.isAbsolute(path) ? path : URL(filePath: folder, directoryHint: .isDirectory).appending(path: path)
            .path(percentEncoded: false)
    }

    func revealCall(_ callID: String, in id: UUID) async {
        guard let session = store.sessions.first(where: { $0.id == id }) else { return }
        switch session.harness {
        case .claudeCode:
            if !isAttached(id), (transcriptBySessionID[id] ?? []).isEmpty {
                await refreshNativeClaudeConversation(for: session)
            }
            await readEarlier(until: { self.holdsCall(callID, in: id) }) {
                guard self.hasEarlierClaudeHistory(session) else { return false }
                await self.readEarlierClaudeHistory(for: session)
                return true
            }
        case .codex:
            if !isAttached(id), codexPresentationBySessionID[id]?.thread == nil {
                await readDetachedCodexThread(for: session)
            }
            await readEarlier(until: { self.holdsCall(callID, in: id) }) {
                guard self.codexPresentationBySessionID[id]?.thread?.turnsNextCursor?.isEmpty == false else { return false }
                await self.loadMoreCodexTurns(for: session)
                return true
            }
        default:
            break
        }
        guard store.sessions.contains(where: { $0.id == id }) else { return }
        conversationPlaceRequests[id] = ConversationPlaceRequest(callID: callID)
    }

    func finishConversationPlace(_ request: ConversationPlaceRequest, in id: UUID) {
        if conversationPlaceRequests[id] == request { conversationPlaceRequests.removeValue(forKey: id) }
    }

    private func readEarlier(until found: () -> Bool, step: () async -> Bool) async {
        for _ in 0..<256 where !found() {
            let before = Date()
            guard await step() else { return }
            if Date().timeIntervalSince(before) < 0.01 { try? await Task.sleep(for: .milliseconds(50)) }
        }
    }

    private func holdsCall(_ callID: String, in id: UUID) -> Bool {
        if let thread = codexPresentationBySessionID[id]?.thread,
           thread.turns.contains(where: { $0.items.contains { $0.id == callID } }) { return true }
        return (transcriptBySessionID[id] ?? []).contains { entry in
            if case let .activity(activity, _) = entry.content { return activity.id == callID }
            return false
        }
    }
}
