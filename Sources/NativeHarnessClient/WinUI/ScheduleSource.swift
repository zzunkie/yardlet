import Foundation
import YardletRemote

@MainActor
struct ScheduleSource {
    struct State {
        var schedules: [ScheduledTask] = []
        var starting: Set<UUID> = []
        var now = Date()
        var jobs: [ScheduledSessionJob] = []
        var marks: [String] = []
        var note: String?
        var problem: String?
        var canEdit = true
        var older: [UUID: RemoteSchedule] = [:]
        var elsewhere: String?
    }

    var read: @MainActor () -> State
    var nextRun: @MainActor (ScheduledTask) -> Date?
    var calendar: @MainActor () -> Calendar = { .autoupdatingCurrent }
    var titles: @MainActor ([ScheduledTask]) -> [UUID: String]
    var context: @MainActor () -> ScheduledTaskContext
    var runNow: @MainActor (UUID) -> Void
    var setEnabled: @MainActor (UUID, Bool) -> Void
    var delete: @MainActor (Set<UUID>, _ completedOnly: Bool) -> Void
    var editor: (@MainActor (UUID?, _ saved: @escaping @MainActor (UUID) -> Void) -> ScheduleEditorDialog)?
    var makeImport: (@MainActor () -> ScheduleImportPane)?
    var needsClock = false

    static func local(_ model: AppModel, log: QAEventLog) -> ScheduleSource {
        let center = model.scheduledTasks
        let context: @MainActor () -> ScheduledTaskContext = {
            var context = model.scheduledTaskContext()
            context.browserProfileName = { schedule in
                guard AppBrowser.isAvailable, let stored = schedule.destination.browserProfile else { return nil }
                let named = AppBrowser.shared.profiles.namedProfiles.map { (id: $0.id, name: $0.name) }
                return ScheduleRunChoices.shownProfile(stored, among: ScheduleRunChoices.profiles(named))?.title
            }
            return context
        }
        return ScheduleSource(
            read: {
                let names = context()
                let places = center.schedules.map {
                    "\(names.projectName($0))|\(names.accountName($0) ?? "")|\(names.browserProfileName($0) ?? "")"
                }
                let tasks = model.store.sessions.map { "\($0.id)\($0.title)\($0.status)\($0.hasUnreadUpdate)" }
                return State(schedules: center.schedules, starting: center.startingIDs, now: center.displayNow,
                             jobs: model.scheduledSessionJobs, marks: tasks + places)
            },
            nextRun: { center.nextRun(of: $0) },
            titles: { model.continuedTaskTitles($0) },
            context: context,
            runNow: { id in Task { await center.runNow(id) } },
            setEnabled: { center.setEnabled($1, for: $0) },
            delete: { ids, _ in center.delete(ids) },
            editor: { id, saved in
                let existing = id.flatMap { center.schedule(id: $0) }
                let draft = existing.map { ScheduleDraft(editing: $0, now: center.now()) } ?? model.newScheduleDraft()
                let desk = LocalScheduleDesk(model: model, draft: draft, isNew: existing == nil, log: log)
                let editor = ScheduleEditorDialog(desk: desk, draft: draft, existing: existing, log: log)
                editor.onSaved = saved
                return editor
            },
            makeImport: { ScheduleImportPane(model: model, log: log) })
    }

    static func remote(_ model: RemoteHostModel, log: QAEventLog) -> ScheduleSource {
        let host = model.schedules
        return ScheduleSource(
            read: {
                let list = host.list, isOlder = !host.canEdit
                let schedules = isOlder ? (list ?? []).compactMap(\.standIn) : host.definitions
                let older = isOlder ? (list ?? []).compactMap { item in UUID(uuidString: item.id).map { ($0, item) } } : []
                let marks = (list ?? []).map { item in
                    isOlder ? "\(item)" : "\(item.id)\(item.nextRunAt ?? 0)\(item.projectName ?? "")\(item.accountName ?? "")"
                } + model.sidebar.sessions.map { "\($0.id)\($0.title)\($0.status)\($0.hasUnreadUpdate)" }
                return State(schedules: schedules, starting: Set(host.starting.compactMap(UUID.init(uuidString:))),
                             now: Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60),
                             jobs: host.sessionJobs.map { $0.current(in: model.sidebar.sessions) }, marks: marks,
                             note: list == nil ? L10n.string("Loading…") : nil,
                             problem: model.commandError, canEdit: host.canEdit,
                             older: Dictionary(older, uniquingKeysWith: { first, _ in first }),
                             elsewhere: isOlder ? L10n.format(
                                 "See its instructions and runs, or edit or delete it, on %@.", model.name) : nil)
            },
            nextRun: { host.nextRun($0) },
            calendar: { host.calendar },
            titles: { schedules in
                let context = host.context
                return Dictionary(schedules.compactMap { schedule in
                    schedule.destination.targetTaskID.flatMap { id in context.task(id).map { (id, $0.title) } }
                }, uniquingKeysWith: { first, _ in first })
            },
            context: { host.context },
            runNow: { host.runNow($0.uuidString) },
            setEnabled: { host.setEnabled($0.uuidString, $1) },
            delete: { host.delete($0, completedOnly: $1) },
            editor: { id, saved in
                let existing = id.flatMap { host.schedule($0.uuidString)?.localDefinition }
                let draft = existing.map { ScheduleDraft(editing: $0, now: Date(), calendar: host.calendar) }
                    ?? ScheduleDraft(now: Date(), calendar: host.calendar)
                let desk = RemoteScheduleDesk(model: model, draft: draft, existing: existing, log: log)
                let editor = ScheduleEditorDialog(desk: desk, draft: draft, existing: existing, log: log)
                editor.onSaved = saved
                return editor
            },
            needsClock: true)
    }
}

extension ScheduledSessionJob {
    func current(in sessions: [SessionRecord]) -> ScheduledSessionJob {
        ScheduledSessionJob(session: sessions.first { $0.id == session.id } ?? session, job: job)
    }
}
