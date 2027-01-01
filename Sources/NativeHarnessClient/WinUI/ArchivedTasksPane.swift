import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ArchivedTasksPane {
    let view = Grid()
    let list: ArchivedTaskList
    var onOpen: () -> Void = {}
    var onGone: () -> Void = {}
    var onUnarchived: (SessionRecord.ID) -> Void = { _ in }
    private let model: AppModel
    private let log: QAEventLog
    private let timeline = ConversationTimeline()
    private let refusal = ConversationStyle.prose("", size: ConversationStyle.calloutSize, tone: .secondary)
    private let note = Border()
    private let ring = ConversationStyle.spinner(size: 16)
    private var unarchive = Button()
    private(set) var reading: ArchivedTaskReading?
    private var opening: SessionRecord.ID?
    private var cache = ConversationProjectionCache()
    private var projectNames = ArchivedProjectNames()
    private var isShown = false
    private var listGeneration = 0
    private var readingGeneration = 0

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        let doors = Doors()
        list = ArchivedTaskList { doors.pane?.open($0) }
        doors.pane = self
        list.onUnarchive = { [weak self] in self?.restore($0, opens: false) }
        makePage()
    }

    private final class Doors {
        weak var pane: ArchivedTasksPane?
    }

    var title: String? { reading?.session.title }

    func show() {
        isShown = true
        follow()
        Task {
            await model.loadArchivedTasks()
            log.write("archived tasks: \(model.store.archivedSessions?.count ?? 0)")
        }
    }

    func hide() {
        isShown = false
        listGeneration += 1
        list.clearSearch()
        close()
    }

    func close() {
        guard reading != nil else { return }
        reading = nil
        readingGeneration += 1
        timeline.loadEarlier = nil
        timeline.show(nil, conversationID: nil, placeholder: nil)
        if isShown { follow() }
    }

    func openFind() -> Bool {
        reading != nil && refusal.visibility == .collapsed && timeline.openFind()
    }

    func findNext(backward: Bool) -> Bool {
        reading != nil && timeline.findNext(backward: backward)
    }

    private func makePage() {
        MailParts.rows(view, [SidebarStyle.star, SidebarStyle.auto])
        view.children.append(timeline.view)
        refusal.textAlignment = .center
        refusal.horizontalAlignment = .center
        refusal.verticalAlignment = .center
        refusal.maxWidth = 380
        refusal.margin = Thickness(left: 16, top: 16, right: 16, bottom: 16)
        refusal.visibility = .collapsed
        view.children.append(refusal)
        note.background = WindowsTheme.input.brush
        note.borderBrush = WindowsTheme.separator.brush
        note.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        note.cornerRadius = ConversationStyle.corners(WindowsTheme.composerCornerRadius)
        note.padding = Thickness(left: 14, top: 10, right: 10, bottom: 10)
        WindowsTheme.conversationColumn(note, top: 6, bottom: 16)
        let bar = Grid()
        bar.columnSpacing = 10
        SidebarStyle.columns(bar, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let mark = SidebarStyle.glyph("\u{E7B8}", size: 14, color: WindowsTheme.secondaryText)
        mark.verticalAlignment = .center
        bar.children.append(mark)
        let words = ConversationStyle.prose(L10n.string("This task is archived. Unarchive it to keep working in it."),
                                            size: ConversationStyle.calloutSize, selectable: false)
        words.verticalAlignment = .center
        try? Grid.setColumn(words, 1)
        bar.children.append(words)
        unarchive = ConversationStyle.grayButton(L10n.string("Unarchive")) { [weak self] in
            guard let self, !PressUnderWay.isUnderWay(self.unarchive), let record = self.reading?.record else { return }
            self.restore(record, opens: true)
        }
        ring.visibility = .collapsed
        let end = ConversationStyle.row([ring, unarchive], spacing: 10)
        end.verticalAlignment = .center
        try? Grid.setColumn(end, 2)
        bar.children.append(end)
        note.child = bar
        try? Grid.setRow(note, 1)
        view.children.append(note)
    }

    private func follow() {
        listGeneration += 1
        let current = listGeneration
        let (archived, projects, error, restoring) = withObservationTracking {
            let archived = model.store.archivedSessions
            let projects = projectNames.names(of: archived ?? [], in: model.projects.projects) {
                model.projects.displayName(for: $0)
            }
            return (archived, projects, model.archivedTaskError, model.unarchivingSessionIDs)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isShown, self.listGeneration == current else { return }
                self.follow()
            }
        }
        if let record = reading?.record {
            let isRestoring = restoring.contains(record.id)
            PressUnderWay.show(isRestoring, on: unarchive)
            ring.isActive = isRestoring
            ring.visibility = isRestoring ? .visible : .collapsed
            if archived?.contains(where: { $0.id == record.id }) == false, !isRestoring, opening != record.id { return onGone() }
        }
        list.show(.init(records: archived, projects: projects, problem: error, restoring: restoring, shown: reading?.record.id))
    }

    private func open(_ record: ArchivedSessionRecord) {
        guard reading?.record.id != record.id else { return }
        let reading = ArchivedTaskReading(record: record)
        self.reading = reading
        cache = ConversationProjectionCache()
        try? AutomationProperties.setName(unarchive, L10n.format("Unarchive %@", record.session.title))
        timeline.workspaceURL = record.session.workspaceURL
        timeline.openHandoff = { [weak self] mark in
            guard let self else { return }
            DesignHandoffDialog(of: mark).show(over: self.timeline.view)
        }
        timeline.senders = model.taskMessageSenders(for: record.session)
        log.write("archived task shown")
        Task { await model.readArchivedConversation(reading) }
        followReading()
        onOpen()
        follow()
    }

    private func followReading() {
        readingGeneration += 1
        let current = readingGeneration
        guard let reading else { return }
        let (outcome, transcript, codex, hasEarlier) = withObservationTracking {
            (reading.outcome, reading.transcript, reading.codexState, reading.hasEarlierHistory)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.readingGeneration == current else { return }
                self.followReading()
            }
        }
        let session = reading.session
        if hasEarlier {
            timeline.loadEarlier = { [weak self, weak reading] in
                guard let self, let reading else { return }
                Task { await self.model.readEarlierArchivedHistory(reading) }
            }
        } else {
            timeline.loadEarlier = nil
        }
        let id = "archived:" + session.id.uuidString
        let reason = switch outcome {
        case .unsupported:
            L10n.format("Yardlet can't show archived %@ conversations. Unarchive the task to open it.", session.harness.displayName)
        case .unavailable:
            L10n.format("This conversation could not be read from %@'s history.", session.harness.displayName)
        case .reading, .shown: ""
        }
        WholeWords.show(reason, in: refusal)
        refusal.visibility = reason.isEmpty ? .collapsed : .visible
        timeline.view.visibility = reason.isEmpty ? .visible : .collapsed
        guard reason.isEmpty else { return timeline.show(nil, conversationID: id, placeholder: nil) }
        let presentation = codex.map {
            var shown = cache.codex($0, workspaceURL: session.workspaceURL, historySelection: nil)
            shown.join(ChainedConversationTurns.others(of: transcript, chain: session.sessionChain, codex: $0), by: cache)
            return shown
        } ?? cache.transcript(transcript, harness: session.harness, status: .ready,
                                latestTurnIsComplete: session.completionState == .completed,
                                latestTurnWasCutOff: session.completionState == .interrupted)
        timeline.switches = NewDesign.shows(.harnessSwitch) ? HarnessSwitchMark.marks(in: session.sessionChain) : []
        timeline.codexTurnIDs = codex.map { state in { Set(state.thread?.turns.map(\.id) ?? []) } }
        timeline.show(presentation, conversationID: id, isLoading: outcome == .reading)
    }

    private func restore(_ record: ArchivedSessionRecord, opens: Bool) {
        log.write("unarchive\(opens ? " and open" : "")")
        if opens { opening = record.id }
        Task {
            await model.unarchive(record)
            let isBack = model.store.sessions.contains { $0.id == record.id }
            log.write(isBack ? "unarchived" : "unarchive failed")
            guard opens else { return }
            if opening == record.id { opening = nil }
            if isBack, reading?.record.id == record.id { onUnarchived(record.id) }
        }
    }
}
