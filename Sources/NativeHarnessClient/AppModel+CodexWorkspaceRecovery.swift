import Foundation

/// A provisional Codex attach: the task stays at its old path until its thread answers at the destination.
struct CodexWorkspaceRecovery {
    let source: SessionRecord
    let folder: URL
    let origin: WorkspaceGitOrigin
    let project: Project?
    let isMovedToChats: Bool
    let runtimeURL: URL
}

private struct WorkspaceSaveFailure: Error {
    let underlying: any Error
}

extension AppModel {
    /// Nil means the caller can offer a linked task carrying the old conversation instead.
    func continueCodexInFolder(_ source: SessionRecord, to folder: URL) async throws -> SessionRecord? {
        guard source.harness == .codex, source.providerSessionID != nil else { return nil }
        if store.archivedSessions == nil { try await store.loadArchivedSessions() }
        guard canRelocateCodex(source), beginConversationChange(of: source.id) else { return nil }
        defer { endConversationChange(of: source.id) }

        if let previous = attachedRuntime(for: source.id) {
            guard await hasNoCodexBackgroundTerminals(source),
                  attachedRuntime(for: source.id)?.handle == previous.handle,
                  canRelocateCodex(source, changing: true) else { return nil }
            await detachRuntime(of: source.id, reason: .workspaceRecovery)?.value
        }
        guard canRelocateCodex(source, changing: true) else { return nil }
        let recovery = CodexWorkspaceRecovery(source: source, folder: folder,
            origin: store.workspaceOrigin(for: folder),
            project: source.isMovedToChats ? nil : projectForNewTask(workspaceURL: folder, projectID: nil),
            isMovedToChats: source.isMovedToChats || startsInChats(in: folder),
            runtimeURL: runtime(of: source).standardizedFileURL)
        var destination = source
        destination.relocateWorkspace(to: folder, origin: recovery.origin, project: recovery.project,
                                      isMovedToChats: recovery.isMovedToChats)
        destination.runtimeExecutableURL = recovery.runtimeURL

        do {
            try await attach(destination, resumesExistingSession: true, workspaceRecovery: recovery)
        } catch let failure as WorkspaceSaveFailure {
            throw failure.underlying
        } catch {
            // The folder may already have been saved before a later attach step failed. Its next
            // send can retry the same thread; do not make a second task in that case.
            if matchingSession(destination) != nil {
                await detachRuntime(of: source.id, reason: .workspaceRecovery)?.value
                throw error
            }
            return nil
        }
        return matchingSession(destination)
    }

    /// Called before the attached handle becomes visible to senders. The local handle alone echoes
    /// the request; a server that still holds the old subscription can ignore a new resume cwd.
    func confirmCodexWorkspace(_ recovery: CodexWorkspaceRecovery, resumed handle: HarnessSessionHandle,
                               on adapter: any HarnessAdapter) async throws {
        let source = recovery.source
        guard let provider = adapter as? any CodexPresentationProviding,
              let state = try? await provider.presentationState(for: handle), let thread = state.thread,
              thread.id == source.providerSessionID, thread.id == handle.providerSessionID,
              state.activeTurnID == nil, thread.status.isSettled, let path = thread.workspacePath,
              PathRules.current.isAbsolute(path),
              Project.isSamePath(URL(filePath: path).resolvingSymlinksInPath(), recovery.folder.resolvingSymlinksInPath()),
              canRelocateCodex(source, changing: true, attaching: true),
              TaskFolderMissing(workspaceURL: recovery.folder) == nil else { throw CancellationError() }
        do {
            guard try await store.relocateWorkspace(id: source.id, to: recovery.folder, origin: recovery.origin,
                project: recovery.project, isMovedToChats: recovery.isMovedToChats,
                runtimeURL: recovery.runtimeURL) != nil else { throw CancellationError() }
        } catch { throw WorkspaceSaveFailure(underlying: error) }
        await refreshTaskFolder(source.id)
        pullRequestDetails.forget(source.id)
        if let workspace = taskWorkspaces.loadedState(for: source.id) {
            workspace.hasRepository = nil
            workspace.review = .init()
        }
    }

    private func canRelocateCodex(_ source: SessionRecord, changing: Bool = false, attaching: Bool = false) -> Bool {
        guard let current = matchingSession(source), TaskFolderMissing(workspaceURL: source.workspaceURL) != nil
        else { return false }
        func sharesThread(_ other: SessionRecord) -> Bool {
            other.id != source.id && other.harness == .codex && other.providerSessionID == source.providerSessionID
                && other.environmentScope == source.environmentScope && other.connection?.homePath == source.connection?.homePath
        }
        guard !store.sessions.contains(where: sharesThread),
              store.archivedSessions?.contains(where: { sharesThread($0.session) }) == false else { return false }

        // The caller already holds the folder change; this operation also holds the conversation
        // while it attaches. All other reasons for keeping its runtime still apply.
        let blockers = TaskBlocker.keepingRuntime.filter {
            $0 != .change && (!changing || $0 != .conversationChange) && (!attaching || $0 != .runtimeStarting)
        }
        guard !isHeld(current, by: blockers) else { return false }
        return !taskWorkspaces.hasFolderBoundState(for: source.id)
            && composerDrafts.tasks.existingDraft(for: source.id)?.diffComments.isEmpty != false
    }
}
