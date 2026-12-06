import Foundation
import YardletRemote

struct DesktopHostCapabilities: Equatable, Sendable {

    var canPickLocalFolder = false
    var canManageLocalProjects = false
    var canImportLocalConversations = false
    var canSignInLocally = false
    var canManageLocalAccounts = false
    var canOpenLocalFilesDirectly = false

    var canStartTasks = false
    var canManageTasks = false
    var offersWorktree = false
    var offersHomeReply = false
    var offersSchedules = false
    var offersHostSettings = false
    var offersHostMail = false
    var offersHostCalendar = false
    var offersSessionRail = false
    var offersFilesPanel = false
    var offersReviewPanel = false
    var offersTerminalPanel = false
    var offersBrowserPanel = false
    var offersSplits = false

    var offersSidePanels: Bool {
        offersFilesPanel || offersReviewPanel || offersTerminalPanel || offersBrowserPanel
    }

    static let local = DesktopHostCapabilities(
        canPickLocalFolder: true, canManageLocalProjects: true, canImportLocalConversations: true,
        canSignInLocally: true, canManageLocalAccounts: true, canOpenLocalFilesDirectly: true,
        canStartTasks: true, canManageTasks: true, offersWorktree: true, offersHomeReply: true,
        offersSchedules: true, offersHostSettings: true, offersHostMail: true, offersHostCalendar: true,
        offersSessionRail: true, offersFilesPanel: true, offersReviewPanel: true, offersTerminalPanel: true,
        offersBrowserPanel: true, offersSplits: true)

    static func remote(snapshot: RemoteResponse) -> DesktopHostCapabilities {
        let startsTasks = snapshot.newTask != nil
        return DesktopHostCapabilities(
            canStartTasks: startsTasks, canManageTasks: snapshot.taskActions == true, offersWorktree: startsTasks,
            offersSchedules: snapshot.scheduledTasks == true, offersHostSettings: snapshot.hostSettings == true,
            offersHostMail: snapshot.hostMail == true, offersHostCalendar: snapshot.hostCalendar == true,
            offersSessionRail: snapshot.taskRail == true, offersFilesPanel: snapshot.workspaceFiles == true,
            offersReviewPanel: snapshot.reviewReading == true, offersTerminalPanel: snapshot.terminals == true,
            offersBrowserPanel: snapshot.browserTabs == true)
    }

    @MainActor
    static func remote(_ host: RemoteHostModel) -> DesktopHostCapabilities {
        let startsTasks = host.newTask != nil
        return DesktopHostCapabilities(
            canStartTasks: startsTasks, canManageTasks: host.taskActions, offersWorktree: startsTasks,
            offersSchedules: host.offersSchedules, offersHostSettings: host.offersHostSettings,
            offersHostMail: host.offersHostMail, offersHostCalendar: host.offersHostCalendar,
            offersSessionRail: host.offersTaskRail, offersFilesPanel: host.offersWorkspaceFiles,
            offersReviewPanel: host.offersReview, offersTerminalPanel: host.offersTerminals,
            offersBrowserPanel: host.offersBrowser)
    }
}
