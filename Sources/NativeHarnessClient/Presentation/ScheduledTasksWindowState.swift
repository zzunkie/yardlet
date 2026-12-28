import Foundation
import Observation

@MainActor
@Observable
final class ScheduledTasksWindowState {
    struct EditorRequest: Identifiable {
        let id = UUID()
        let draft: ScheduleDraft
        let existing: ScheduledTask?
        var error: String?
    }

    var isShowing = false
    var selection: UUID?
    var editor: EditorRequest?
    var pendingDelete: UUID?
    var pendingDeleteCompleted: Set<UUID>?
    var isImporting = false
    var importListing: ScheduleImportListing?
    var expandedSections: Set<ScheduleListSections.Section> = []

    var hasModal: Bool { editor != nil || pendingDelete != nil || pendingDeleteCompleted != nil || isImporting }
}

