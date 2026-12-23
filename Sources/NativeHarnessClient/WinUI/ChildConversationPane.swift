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
    private let note = SidePanelParts.notice(L10n.string("Showing recent conversation"))
    private let stopButton: Button
    private let refreshButton: Button
    private var generation = 0
    private var work: Task<Void, Never>?
    private var savedChanges: String?
    private var stop: (@MainActor () -> Void)?
    private var hasShown = false

    init(id: String, title: String, workspaceURL: URL?, source: Source, onClose: @escaping @MainActor () -> Void) {
        self.id = id
        self.source = source
        stopButton = ComposerParts.iconButton(ComposerParts.Glyph.stop, name: L10n.string("Stop agent"), size: 12,
                                              foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        refreshButton = ComposerParts.iconButton("\u{E72C}", name: L10n.string("Refresh"), size: 12,
                                                 foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        timeline.workspaceURL = workspaceURL
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.children.append(SidePanelParts.toolbar(title: title, trailing: [stopButton, refreshButton], onClose: onClose))
        note.visibility = .collapsed
        try? Grid.setRow(note, 1)
        view.children.append(note)
        try? Grid.setRow(slot, 2)
        view.children.append(slot)
        stopButton.visibility = .collapsed
        stopButton.click.addHandler { [weak self] _, _ in self?.stop?() }
        refreshButton.click.addHandler { [weak self] _, _ in self?.refresh() }
        if case .live = source { refreshButton.visibility = .collapsed }
        slot.child = SidePanelParts.loading(L10n.string("Loading…"))
        follow()
    }

    func close() {
        generation += 1
        work?.cancel()
        work = nil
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
                guard !self.hasShown else { return }
                self.showEmpty(L10n.string("Child conversation unavailable"), error.localizedDescription)
            }
        }
    }

    private func show(_ reading: Reading) {
        stop = reading.stop
        stopButton.visibility = reading.stop == nil ? .collapsed : .visible
        note.visibility = reading.isTruncated ? .visible : .collapsed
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

    private func showEmpty(_ title: String, _ detail: String?) {
        slot.child = SidePanelParts.emptyState(title: title, detail: detail, glyph: ConversationStyle.Glyph.message)
    }
}
