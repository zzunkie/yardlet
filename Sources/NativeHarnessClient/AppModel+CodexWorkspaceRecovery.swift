import Foundation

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
        let origin = await store.resolvedWorkspaceOrigin(for: folder)
        let project = source.isMovedToChats ? nil : await projectForNewTask(workspaceURL: folder, projectID: nil)
        let staysInChats = if source.isMovedToChats { true } else { await startsInChats(in: folder) }
        guard canRelocateCodex(source, changing: true) else { return nil }
        let recovery = CodexWorkspaceRecovery(source: source, folder: folder,
            origin: origin,
            project: project,
            isMovedToChats: staysInChats,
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
            if matchingSession(destination) != nil {
                await detachRuntime(of: source.id, reason: .workspaceRecovery)?.value
                throw error
            }
            return nil
        }
        return matchingSession(destination)
    }

    func confirmCodexWorkspace(_ recovery: CodexWorkspaceRecovery, resumed handle: HarnessSessionHandle,
                               on adapter: any HarnessAdapter) async throws {
        let source = recovery.source, folder = recovery.folder
        guard let provider = adapter as? any CodexPresentationProviding,
              let state = try? await provider.presentationState(for: handle), let thread = state.thread,
              thread.id == source.providerSessionID, thread.id == handle.providerSessionID,
              state.activeTurnID == nil, thread.status.isSettled, let path = thread.workspacePath,
              PathRules.current.isAbsolute(path),
              await DiskLook.answer(at: folder, {
                  Project.isSamePath(URL(filePath: path).resolvingSymlinksInPath(), folder.resolvingSymlinksInPath())
                      && TaskFolderMissing(workspaceURL: folder) == nil
              }),
              canRelocateCodex(source, changing: true, attaching: true) else { throw CancellationError() }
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
        let folder = source.workspaceURL
        guard let current = matchingSession(source),
              (DiskLook.isQuick(folder) ? TaskFolderMissing(workspaceURL: folder) : missingTaskFolders[source.id]) != nil
        else { return false }
        func sharesThread(_ other: SessionRecord) -> Bool {
            other.id != source.id && other.harness == .codex && other.providerSessionID == source.providerSessionID
                && other.environmentScope == source.environmentScope && other.connection?.homePath == source.connection?.homePath
        }
        guard !store.sessions.contains(where: sharesThread),
              store.archivedSessions?.contains(where: { sharesThread($0.session) }) == false else { return false }

        let blockers = TaskBlocker.keepingRuntime.filter {
            $0 != .change && (!changing || $0 != .conversationChange) && (!attaching || $0 != .runtimeStarting)
        }
        guard !isHeld(current, by: blockers) else { return false }
        return !taskWorkspaces.hasFolderBoundState(for: source.id)
            && composerDrafts.tasks.existingDraft(for: source.id)?.diffComments.isEmpty != false
    }
}
