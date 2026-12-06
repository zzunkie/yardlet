import SwiftUI

/// Available actions belong to the host that owns the task and its filesystem.
struct TaskFolderMissingNotice {
    let missing: TaskFolderMissing
    let isRecreating: Bool
    let recreateWorktree: @MainActor () -> Void
    var recreateFolder: (@MainActor () -> Void)?
    var continueInOrigin: (@MainActor () -> Void)?
    var chooseFolder: (@MainActor () -> Void)?
    var archiveTask: (@MainActor () -> Void)?

    @MainActor
    static func local(_ missing: TaskFolderMissing, for session: SessionRecord, model: AppModel,
                      pickFolder: @escaping @MainActor () -> URL?) -> Self {
        let id = session.id
        var notice = Self(missing: missing, isRecreating: model.recoveringTaskFolders.contains(id),
                          recreateWorktree: { Task { await model.recreateTaskWorktree(id) } })
        if missing.canRecreateEmptyFolder {
            notice.recreateFolder = { Task { await model.recreateMissingFolder(id) } }
        }
        guard !model.store.isTemporary(id) else { return notice }
        if let origin = missing.availableOrigin {
            notice.continueInOrigin = { Task { await model.continueInAnotherFolder(id, to: origin) } }
        }
        notice.chooseFolder = {
            if let folder = pickFolder() { Task { await model.continueInAnotherFolder(id, to: folder) } }
        }
        if !AppModel.isWorking(session) {
            notice.archiveTask = { Task { await model.archiveTaskWithMissingFolder(id) } }
        }
        return notice
    }
}

private struct TaskFolderMissingNoticeKey: EnvironmentKey {
    static let defaultValue: TaskFolderMissingNotice? = nil
}

extension EnvironmentValues {
    /// The shown task's folder is gone.
    var taskFolderMissing: TaskFolderMissingNotice? {
        get { self[TaskFolderMissingNoticeKey.self] }
        set { self[TaskFolderMissingNoticeKey.self] = newValue }
    }
}

struct TaskFolderMissingBanner: View {
    let notice: TaskFolderMissingNotice

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("Task folder not found"))
                    .font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                SentAttachmentFlow(spacing: 6, alignsTrailing: false) {
                    if notice.missing.worktreeBranch != nil {
                        Button(L10n.string("Recreate worktree"), action: notice.recreateWorktree)
                    } else if let recreate = notice.recreateFolder {
                        Button(L10n.string("Recreate empty folder"), action: recreate)
                    }
                    if let origin = notice.continueInOrigin {
                        Button(L10n.string("Continue in original repository"), action: origin)
                    }
                    if let choose = notice.chooseFolder {
                        Button(L10n.string("Choose another folder…"), action: choose)
                    }
                    if let archive = notice.archiveTask {
                        Button(L10n.string("Archive this task"), action: archive)
                    }
                }
                .controlSize(.small)
                .disabled(notice.isRecreating)
                .parityPointer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(ParityTheme.separator, lineWidth: 1)
        }
        // The composer's column, so the fact sits over the message it keeps.
        .conversationColumn()
        .accessibilityElement(children: .contain)
    }

    private var detail: String {
        if let branch = notice.missing.worktreeBranch {
            L10n.format("This task's worktree %@ was removed. Its branch %@ is still there.", notice.missing.path, branch)
        } else {
            L10n.format("This task's folder %@ no longer exists.", notice.missing.path)
        }
    }
}
