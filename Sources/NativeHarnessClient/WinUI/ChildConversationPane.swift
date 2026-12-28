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
    private var isPaused = false

    init(id: String, workspaceURL: URL?, links: ConversationLinks, source: Source) {
        self.id = id
        self.source = source
        timeline.workspaceURL = workspaceURL
        timeline.links = links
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
        refreshButton.click.addHandler { [weak self] _, _ in self?.refresh() }
        if case .live = source { refreshButton.visibility = .collapsed }
        slot.child = SidePanelParts.loading(L10n.string("Loading…"))
        follow()
    }

    var headerActions: [FrameworkElement] { [stopButton, refreshButton] }
    var searched: ConversationTimeline? { hasShown ? timeline : nil }

    func close() {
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

    private func follow() {
        generation += 1
        let current = generation
        let changed: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: Self.pause)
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

    private func refresh() {
        guard case let .saved(_, read) = source else { return }
        work?.cancel()
        refreshButton.isEnabled = false
        work = Task { [weak self] in
            let result: Result<Reading, any Error>
            do { result = .success(try await read()) } catch { result = .failure(error) }
            guard !Task.isCancelled, let self else { return }
            self.refreshButton.isEnabled = true
            switch result {
            case let .success(reading): self.show(reading)
            case let .failure(error):
                let title = L10n.string("Child conversation unavailable")
                guard self.hasShown else { return self.showEmpty(title, error.localizedDescription) }
                self.showNote(title + "\n" + error.localizedDescription)
            }
        }
    }

    private func show(_ reading: Reading) {
        stop = reading.stop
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
