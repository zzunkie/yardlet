import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class RemoteHostArchivePane {
    let list = ArchivedTaskList()
    private let model: RemoteHostModel
    private let log: QAEventLog
    private var more = Button()
    private var listedTasks: Set<String>?
    private var wasConnected = false
    private var needsReading = false
    private static let mostPages = 50
    private var isReadingOn = false
    private var searchedInVain: String?
    private var isShown = false
    private var generation = 0

    init(model: RemoteHostModel, log: QAEventLog) {
        self.model = model
        self.log = log
        list.onSearch = { [weak self] in
            if self?.isShown == true { self?.follow() }
        }
        list.onUnarchive = { [weak self] in self?.restore($0) }
        more = ConversationStyle.grayButton(L10n.string("Load more")) { [weak self] in self?.readMore() }
        more.horizontalAlignment = .center
        list.page.show(foot: more, underLine: false)
        list.page.foot.visibility = .collapsed
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        model.commandError = nil
        listedTasks = nil
        wasConnected = false
        needsReading = false
        searchedInVain = nil
        follow()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        generation += 1
        model.archivePages = 0
        list.clearSearch()
    }

    private func follow() {
        generation += 1
        let current = generation
        let (read, hasMore, isConnected, isLit, tasks, isOffered, isReading) = withObservationTracking {
            (ArchivedTaskList.State(
                records: model.archivedTasks,
                projects: Dictionary((model.archivedTasks ?? []).map {
                    ($0.id, model.archiveProjectNames[$0.id] ?? L10n.string("Chats"))
                }, uniquingKeysWith: { first, _ in first }),
                problem: model.commandError, restoring: model.restoringArchived, canRestore: model.looksConnected),
             model.archiveCursor != nil, model.isConnected, model.looksConnected, Set(model.tasks.map(\.id)), model.taskActions, model.readingArchive)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isShown, self.generation == current else { return }
                self.follow()
            }
        }
        guard isOffered else { return list.page.onBack() }
        list.page.foot.visibility = hasMore ? .visible : .collapsed
        more.opacity = isReading || !isLit ? 0.5 : 1
        more.isHitTestVisible = !isReading && isLit
        let status = isReading ? L10n.string("In progress") : isLit ? "" : L10n.string("Not connected")
        try? AutomationProperties.setItemStatus(more, status)

        let mayHaveChanged = listedTasks.map {
            RemoteHostModel.mayChangeArchive(tasks, from: $0, archived: read.records ?? [])
        } ?? true
        if mayHaveChanged || isConnected && !wasConnected { needsReading = true }
        wasConnected = isConnected
        listedTasks = tasks
        if isConnected, !isReading {
            if needsReading {
                needsReading = false
                self.read()
            } else if hasMore {
                readOn()
            }
        }
        var state = read
        state.isReadingOn = isReadingOn
        list.show(state)
    }

    private var findsNothing: Bool {
        guard isShown, !list.query.isEmpty, let records = model.archivedTasks else { return false }
        return list.findsNothing(in: records) { model.archiveProjectNames[$0.id] ?? L10n.string("Chats") }
    }

    private func readOn() {
        guard !isReadingOn, searchedInVain != list.query, findsNothing else { return }
        isReadingOn = true
        Task { [weak self, model, log] in
            await model.loadArchivedTasks(upTo: Self.mostPages) { self?.findsNothing == true }
            guard let self else { return }
            isReadingOn = false
            guard isShown else { return }
            if findsNothing { searchedInVain = list.query }
            log.write("host archived tasks: \(model.archivedTasks?.count ?? 0) read to search")
            follow()
        }
    }

    private func read(reset: Bool = true) {
        searchedInVain = nil
        Task { [weak self, model, log] in
            await model.loadArchivedTasks(reset: reset)
            guard self?.isShown == true else { return }
            log.write("host archived tasks: \(model.archivedTasks?.count ?? 0)\(model.archiveCursor == nil ? "" : ", more")")
        }
    }

    private func readMore() {
        if model.looksConnected, !model.readingArchive { read(reset: false) }
    }

    private func restore(_ record: ArchivedSessionRecord) {
        log.write("host unarchive")
        model.commandError = nil
        Task { [model] in await model.restoreTask(record) }
    }
}
