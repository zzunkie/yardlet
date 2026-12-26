import Foundation

extension AppModel {
    func followMovedClaudeFolder(of session: SessionRecord) async -> Bool {
        guard !isVisualFixture, session.harness == .claudeCode, session.environmentScope == .native,
              let id = session.providerSessionID?.lowercased() else { return false }
        let root = claudeDesktopSessionsRoot
        let config = ClaudeSubagentTranscriptReader.configDirectory(connection: session.connection)
        let folder = await Task.detached(priority: .userInitiated) {
            ClaudeDesktopSessionCatalog.followedConversations(root: root, configDirectory: config)
                .first { $0.conversation.providerSessionID.lowercased() == id }
                .flatMap { SessionListFollow.movedFolder(of: session, in: $0.conversation) }
        }.value
        guard let folder else { return false }
        return await moveClaudeTask(session, to: folder)
    }

    @discardableResult
    func moveClaudeTask(_ source: SessionRecord, to folder: URL) async -> Bool {
        let id = source.id
        guard await canMoveClaudeTask(source, to: folder), !isHeld(source, by: [.change]),
              beginTaskFolderRecovery(id) else { return false }
        defer { endTaskFolderRecovery(id) }
        if isAttached(id) {
            await detachRuntime(of: id, reason: .workspaceRecovery)?.value
        }
        let origin = await store.resolvedWorkspaceOrigin(for: folder)
        guard let current = matchingSession(source) else { return false }
        let own = current.isMovedToChats ? nil : projects.project(for: current)
        let followsProjectFolder = own.map { canMoveProjectFolder($0, of: current, to: folder, origin: origin) } == true
        let project: Project?
        if var moved = own {
            if followsProjectFolder { moved.replaceRoot(source.workspaceURL, with: folder) }
            project = moved
        } else {
            project = current.isMovedToChats ? nil : await projectForNewTask(workspaceURL: folder, projectID: nil)
        }
        let staysInChats = if current.isMovedToChats { true } else if project != nil { false } else {
            await startsInChats(in: folder)
        }
        guard await canMoveClaudeTask(source, to: folder), !isAttached(id),
              let latest = matchingSession(source), latest.projectID == current.projectID,
              latest.isMovedToChats == current.isMovedToChats,
              (try? await store.relocateWorkspace(id: id, to: folder, origin: origin, project: project,
                                                  isMovedToChats: staysInChats,
                                                  runtimeURL: source.runtimeExecutableURL)) != nil else { return false }
        if let own, followsProjectFolder { projects.replaceRoot(source.workspaceURL, with: folder, in: own.id) }
        if let moved = store.sessions.first(where: { $0.id == id }) { await lookForTaskFolder(moved) }
        if let workspace = taskWorkspaces.loadedState(for: id) {
            workspace.hasRepository = nil
            workspace.review = .init()
        }
        return true
    }

    private func canMoveClaudeTask(_ source: SessionRecord, to folder: URL) async -> Bool {
        let left = source.workspaceURL
        guard await DiskLook.answer(at: left, { TaskFolderMissing(workspaceURL: left) }) != nil,
              await DiskLook.answer(at: folder, { TaskFolderMissing(workspaceURL: folder) }) == nil,
              let current = matchingSession(source), current.harness == .claudeCode,
              current.environmentScope == .native else { return false }
        let blockers = TaskBlocker.keepingRuntime.filter { $0 != .change && $0 != .queuedMessages }
        return !isHeld(current, by: blockers) && !taskWorkspaces.hasUnsavedFiles(for: source.id)
            && composerDrafts.tasks.existingDraft(for: source.id)?.diffComments.isEmpty != false
    }

    private func canMoveProjectFolder(_ project: Project, of source: SessionRecord, to folder: URL,
                                      origin: WorkspaceGitOrigin) -> Bool {
        !project.isHidden && project.contains(root: source.workspaceURL) && projects.project(containingRoot: folder) == nil
            && !origin.isWorktree && !projects.isChatFolder(folder) && !sessionListFollowSkipsFolder(folder)
            && !store.sessions.contains {
                $0.id != source.id && $0.projectID == nil && !$0.isMovedToChats
                    && [$0.workspaceURL, $0.originWorkspaceURL].compactMap(\.self)
                        .contains { Project.isSamePath($0, source.workspaceURL) }
            }
    }
}
