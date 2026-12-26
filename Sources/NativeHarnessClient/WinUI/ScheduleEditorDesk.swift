import Foundation
import WinUI

@MainActor
protocol ScheduleRunRows: AnyObject {
    var view: StackPanel { get }
    var onPick: (ScheduleRunChoices.Picks) -> Void { get set }
    func show(_ picks: ScheduleRunChoices.Picks)
    func close()
}

@MainActor
protocol ScheduleEditorDesk: AnyObject {
    var calendar: Calendar { get }
    var projects: [Project] { get }
    var tasks: [SessionRecord] { get }
    var harnesses: [ScheduleRunChoices.Option] { get }
    var rows: any ScheduleRunRows { get }
    var onChange: () -> Void { get set }
    var onFound: (RemoteScheduleOptions.Found) -> Void { get set }
    func now() -> Date
    func task(_ id: UUID) -> SessionRecord?
    func projectName(_ session: SessionRecord) -> String
    func folderTitle(_ path: String) -> String
    func offersWorktree(_ place: ScheduleDraft.Place) -> Bool
    func firstAccount(for harness: HarnessKind) -> String?
    func isReady(_ picks: ScheduleRunChoices.Picks, mode: ScheduleDestination.Mode) -> Bool
    func save(_ schedule: ScheduledTask, confirmed: Bool) async -> ScheduleSaveOutcome
}

enum ScheduleSaveOutcome {
    case saved(UUID)
    case asks(ComposerPermissionSlot.Confirmation)
    case failed(String)
}

@MainActor
final class LocalScheduleDesk: ScheduleEditorDesk {
    var onChange: () -> Void = {}
    var onFound: (RemoteScheduleOptions.Found) -> Void = { _ in }
    let calendar = Calendar.autoupdatingCurrent
    let rows: any ScheduleRunRows
    private let model: AppModel
    private let isNew: Bool

    init(model: AppModel, draft: ScheduleDraft, isNew: Bool, log: QAEventLog) {
        self.model = model
        self.isNew = isNew
        rows = ScheduleRunChoices(model: model, picks: .init(draft, projects: model.projects.projects), log: log)
    }

    var projects: [Project] { model.projects.projects }
    var tasks: [SessionRecord] { model.sidebarSessions }
    var harnesses: [ScheduleRunChoices.Option] {
        model.runtimeSelections.newTaskDescriptors.map { .init(value: $0.id.rawValue, title: $0.displayName) }
    }

    func now() -> Date { model.scheduledTasks.now() }
    func task(_ id: UUID) -> SessionRecord? { model.store.sessions.first { $0.id == id } }
    func projectName(_ session: SessionRecord) -> String { model.projects.displayName(for: session) }
    func folderTitle(_ path: String) -> String { ProjectSidebarPresentation.abbreviatedPath(for: URL(filePath: path)) }
    func offersWorktree(_ place: ScheduleDraft.Place) -> Bool { place != .chat }
    func firstAccount(for harness: HarnessKind) -> String? { model.connections.selection[harness] }
    func isReady(_ picks: ScheduleRunChoices.Picks, mode: ScheduleDestination.Mode) -> Bool { true }

    func save(_ schedule: ScheduledTask, confirmed: Bool) async -> ScheduleSaveOutcome {
        if isNew { model.scheduledTasks.create(schedule) } else { model.scheduledTasks.update(schedule) }
        return .saved(schedule.id)
    }
}
