import Foundation
import YardletRemote

/// What the computer a desktop window shows lets that window do: this computer (`local`), or another computer's
/// Yardlet followed over the remote (`remote`, docs/REMOTE_PROTOCOL.md). The Mac's and the Windows app's screens read
/// these instead of asking which kind of window they are in, so a surface is drawn once and offered where its host
/// allows it (docs/ARCHITECTURE.md, "Desktop cross-surface parity").
///
/// Two kinds of fact are kept apart. The host-local ones need this computer's own disk, sign-ins or accounts, and no
/// remote host offers them to another computer. The others are protocol features a host advertises in its snapshot
/// answer; a host too old to name one offers none of it.
struct DesktopHostCapabilities: Equatable, Sendable {
    // MARK: This computer only

    /// Add project with this computer's folder picker.
    var canPickLocalFolder = false
    /// Edit, remove and reveal this computer's projects and folders (`TaskSource.managesProjects`).
    var canManageLocalProjects = false
    /// Import conversations saved by the harnesses on this computer.
    var canImportLocalConversations = false
    /// Sign a harness in on this computer.
    var canSignInLocally = false
    /// The Account Center over this computer's own provider connections.
    var canManageLocalAccounts = false
    /// Open a task's files in this computer's own apps, without reading them over the remote first.
    var canOpenLocalFilesDirectly = false

    // MARK: Offered by the host

    /// Home and New task start a task there (`TaskSource.startsTasks`).
    var canStartTasks = false
    /// Rename, delete, mark unread and move tasks there (`TaskSource.managesTasks`).
    var canManageTasks = false
    /// New worktree may be offered when a task starts; the host still decides it per project
    /// (`RemoteNewTaskForm.worktree`).
    var offersWorktree = false
    /// Home answers a waiting task in the new task's composer's place.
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
    /// Split views of several tasks in one window.
    var offersSplits = false

    /// Whether any side panel opens beside a task.
    var offersSidePanels: Bool {
        offersFilesPanel || offersReviewPanel || offersTerminalPanel || offersBrowserPanel
    }

    /// This computer: everything.
    static let local = DesktopHostCapabilities(
        canPickLocalFolder: true, canManageLocalProjects: true, canImportLocalConversations: true,
        canSignInLocally: true, canManageLocalAccounts: true, canOpenLocalFilesDirectly: true,
        canStartTasks: true, canManageTasks: true, offersWorktree: true, offersHomeReply: true,
        offersSchedules: true, offersHostSettings: true, offersHostMail: true, offersHostCalendar: true,
        offersSessionRail: true, offersFilesPanel: true, offersReviewPanel: true, offersTerminalPanel: true,
        offersBrowserPanel: true, offersSplits: true)

    /// Another computer, from its answer to `snapshot` (§15): what it advertises there, nothing of this computer's own.
    /// Home's reply and split views are not part of the remote protocol, so no host offers them.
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

    /// Another computer as its window follows it now: the same facts, as `RemoteHostModel` keeps them from the last
    /// snapshot answer (and, before one, from what the window last showed).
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
