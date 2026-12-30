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
    var isReached: Bool { get }
    func lookForLostSave() async -> ScheduleSaveOutcome
}

extension ScheduleEditorDesk {
    var isReached: Bool { true }
    func lookForLostSave() async -> ScheduleSaveOutcome { .failed(L10n.string("What you typed here is not saved yet.")) }
}

enum ScheduleSaveOutcome {
    case saved(UUID)
    case asks(ComposerPermissionSlot.Confirmation)
    case failed(String)
    case unreached(String)
}

@MainActor
final class LocalScheduleDesk: ScheduleEditorDesk {
    var onChange: () -> Void = {}
    var onFound: (RemoteScheduleOptions.Found) -> Void = { _ in }
    let calendar = Calendar.autoupdatingCurrent
    let rows: any ScheduleRunRows
    private let model: AppModel
    private let existing: ScheduledTask?

    init(model: AppModel, draft: ScheduleDraft, existing: ScheduledTask?, log: QAEventLog) {
        self.model = model
        self.existing = existing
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
        guard let existing else {
            model.scheduledTasks.create(schedule)
            return .saved(schedule.id)
        }
        return model.scheduledTasks.save(schedule, openedAs: existing) ? .saved(schedule.id)
            : .failed(L10n.string("This scheduled task was deleted."))
    }
}
