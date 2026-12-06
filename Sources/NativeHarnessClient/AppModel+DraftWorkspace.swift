import Foundation

extension AppModel {
    func handOffDraftWorkspace(to taskID: UUID) {
        let client = taskWorkspaces.draft.browserClient
        taskWorkspaces.handOffDraft(to: taskID)
        client?.moveTabs(fromSession: TaskWorkspaceStore.draftID, toSession: taskID)
    }
}
