import Foundation

struct TaskFolderMissingNotice {
    struct Action {
        let title: String
        let run: @MainActor () -> Void
    }

    let missing: TaskFolderMissing
    let isRecreating: Bool
    let recreateWorktree: @MainActor () -> Void
    var recreateFolder: (@MainActor () -> Void)?
    var continueInMoved: (@MainActor () -> Void)?
    var continueInOrigin: (@MainActor () -> Void)?
    var chooseFolder: (@MainActor () -> Void)?
    var archiveTask: (@MainActor () -> Void)?

    @MainActor
    static func local(_ missing: TaskFolderMissing, for session: SessionRecord, model: AppModel,
                      openTask: (@MainActor (SessionRecord.ID) -> Void)? = nil,
                      pickFolder: @escaping @MainActor (@escaping @MainActor (URL) -> Void) -> Void) -> Self {
        let id = session.id
        var notice = Self(missing: missing, isRecreating: model.recoveringTaskFolders.contains(id),
                          recreateWorktree: { Task { await model.recreateTaskWorktree(id) } })
        if missing.canRecreateEmptyFolder {
            notice.recreateFolder = { Task { await model.recreateMissingFolder(id) } }
        }
        guard !model.store.isTemporary(id) else { return notice }
        let continueTask: @MainActor (URL) -> Void = { folder in
            Task {
                guard let task = await model.continueInAnotherFolder(id, to: folder, selects: openTask == nil),
                      task.id != id else { return }
                openTask?(task.id)
            }
        }
        if let origin = missing.availableOrigin { notice.continueInOrigin = { continueTask(origin) } }
        notice.chooseFolder = { pickFolder(continueTask) }
        if !AppModel.isWorking(session) {
            if let moved = missing.movedTo { notice.continueInMoved = { continueTask(moved) } }
            notice.archiveTask = { Task { await model.archiveTaskWithMissingFolder(id) } }
        }
        return notice
    }

    var detail: String {
        if let branch = missing.worktreeBranch {
            L10n.format("This task's worktree %@ was removed. Its branch %@ is still there.", missing.path, branch)
        } else {
            L10n.format("This task's folder %@ no longer exists.", missing.path)
        }
    }

    var actions: [Action] {
        let choices: [(String, (@MainActor () -> Void)?)] = [
            ("Use the moved folder", continueInMoved),
            ("Recreate worktree", missing.worktreeBranch == nil ? nil : recreateWorktree),
            ("Recreate empty folder", missing.worktreeBranch == nil ? recreateFolder : nil),
            ("Continue in original repository", continueInOrigin),
            ("Choose another folder…", chooseFolder),
            ("Archive this task", archiveTask),
        ]
        return choices.compactMap { title, run in run.map { Action(title: L10n.string(title), run: $0) } }
    }
}
