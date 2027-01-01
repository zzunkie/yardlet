import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class ChildConversationPane {
    struct Reading {
        var presentation: ConversationPresentation?
        var isTruncated = false
        var stop: (@MainActor () -> Void)?
        var missing: String?
    }

    enum Source {
        case live(@MainActor () -> Reading)
        case saved(changes: @MainActor () -> String, read: @MainActor () async throws -> Reading)
    }

    let view = Grid()
    let timeline = ConversationTimeline()

    private static let pause = Duration.milliseconds(200)
    private let id: String
    private let source: Source
    private let slot = Border()
    private let note = SidePanelParts.notice("")
    private let stopButton = SidePanelParts.headerButton(ComposerParts.Glyph.stop, "Stop agent")
    private let refreshButton = SidePanelParts.headerButton("\u{E72C}", "Refresh")
    private var generation = 0
    private var work: Task<Void, Never>?
    private var savedChanges: String?
    private var stop: (@MainActor () -> Void)?
    private var hasShown = false
    private var hasBegun = false
    private var isClosed = false
    private var turns = ChildReadingTurns()
    private var pace = ChildConversationPane.pause
    private var isPaused = false

    init(id: String, workspaceURL: URL?, links: ConversationLinks, source: Source) {
        self.id = id
        self.source = source
        timeline.workspaceURL = workspaceURL
        timeline.links = links
        timeline.pinsMessage = false
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        note.visibility = .collapsed
        note.textAlignment = .center
        view.children.append(note)
        try? Grid.setRow(slot, 1)
        view.children.append(slot)
        stopButton.visibility = .collapsed
        stopButton.click.addHandler { [weak self] _, _ in self?.stop?() }
        refreshButton.click.addHandler { [weak self] _, _ in self?.refresh(byHand: true) }
        if case .live = source { refreshButton.visibility = .collapsed }
        guard case .live = source else {
            slot.child = SidePanelParts.loading(L10n.string("Loading…"))
            follow()
            return
        }
        view.loaded.addHandler { [weak self] _, _ in self?.begin() }
    }

    var headerActions: [FrameworkElement] { [stopButton, refreshButton] }
    var searched: ConversationTimeline? { hasShown ? timeline : nil }

    func close() {
        isClosed = true
        generation += 1
        work?.cancel()
        work = nil
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused { generation += 1 } else { follow() }
        timeline.isPaused = paused
    }

    private func begin() {
        guard !hasBegun else { return }
        hasBegun = true
        if !isPaused { follow() }
    }

    private func follow() {
        guard !isClosed else { return }
        generation += 1
        let current = generation, pace = pace
        let changed: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: pace)
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        switch source {
        case let .live(read):
            show(withObservationTracking(read, onChange: changed))
        case let .saved(changes, _):
            let changes = withObservationTracking(changes, onChange: changed)
            guard changes != savedChanges else { return }
            savedChanges = changes
            refresh()
        }
    }

    private func refresh(byHand: Bool = false) {
        guard !isClosed, case let .saved(_, read) = source else { return }
        guard turns.ask(at: ContinuousClock.now, byHand: byHand) != .wait else { return }
        work?.cancel()
        PressUnderWay.show(true, on: refreshButton)
        work = Task { [weak self] in
            let result: Result<Reading, any Error>
            do { result = .success(try await read()) } catch { result = .failure(error) }
            guard !Task.isCancelled, let self, !self.isClosed else { return }
            PressUnderWay.show(false, on: self.refreshButton)
            defer { self.readAgain() }
            switch result {
            case let .success(reading): self.show(reading)
            case let .failure(error):
                let title = L10n.string("Child conversation unavailable")
                guard self.hasShown else { return self.showEmpty(title, error.localizedDescription) }
                self.showNote(title + "\n" + error.localizedDescription)
            }
        }
    }

    private func readAgain() {
        guard turns.finish() else { return }
        savedChanges = nil
        guard !isPaused else { return }
        generation += 1
        let current = generation, pace = pace
        Task { [weak self] in
            try? await Task.sleep(for: pace)
            guard let self, self.generation == current else { return }
            self.follow()
        }
    }

    private func show(_ reading: Reading) {
        let began = ContinuousClock.now
        defer { pace = RedrawPace.pause(after: ContinuousClock.now - began, from: Self.pause) }
        stop = reading.stop
        if stop == nil, hasShown, KeptKeyboard(in: stopButton) != nil { timeline.holdKeyboard() }
        stopButton.visibility = reading.stop == nil ? .collapsed : .visible
        showNote(reading.isTruncated ? L10n.string("Showing recent conversation") : nil)
        guard let presentation = reading.presentation, !presentation.turns.isEmpty else {
            hasShown = false
            if let missing = reading.missing {
                showEmpty(L10n.string("Child conversation unavailable"), missing)
            } else if case .saved = source {
                showEmpty(L10n.string("No child conversation yet"), nil)
            }
            return
        }
        if !hasShown { slot.child = timeline.view }
        hasShown = true
        timeline.show(presentation, conversationID: id)
    }

    private func showNote(_ words: String?) {
        let isNew = words != WholeWords.plain(note.text) || note.visibility == .collapsed
        if let words { WholeWords.show(words, in: note) }
        note.visibility = words == nil ? .collapsed : .visible
        if isNew, let words { ScreenReader.say(words, from: note) }
    }

    private func showEmpty(_ title: String, _ detail: String?) {
        slot.child = SidePanelParts.emptyState(title: title, detail: detail, glyph: ConversationStyle.Glyph.message)
    }
}
