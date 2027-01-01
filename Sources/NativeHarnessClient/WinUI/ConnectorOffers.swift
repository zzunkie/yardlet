import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConnectorSetupTiles {
    let view = StackPanel()
    private(set) var places: [String: FrameworkElement] = [:]
    private var rows: [String: Row] = [:]

    private struct Row {
        let dot: Ellipse
        let word: TextBlock
        let button: Button
    }

    init(tiles: [ConnectorSetupTile], onOpen: @escaping @MainActor (ConnectorPreset) -> Void) {
        view.spacing = 4
        let title = SettingsGroup.groupTitle(L10n.string("Set up in one go"))
        title.margin = Thickness(left: SettingsStyle.titleLeading, top: SettingsStyle.look.partGap(16), right: 0, bottom: 0)
        view.children.append(title)
        view.children.append(SettingsGroup.text(L10n.string("For services that need an app of your own.")))
        let group = SettingsGroup()
        for tile in tiles {
            let row = Row(dot: ConnectorSetupParts.dot(.notConnected), word: ConnectorSetupParts.word(),
                          button: SettingsGroup.button("") {
                              if let preset = ConnectorPreset.preset(id: tile.id) { onOpen(preset) }
                          })
            rows[tile.id] = row
            let (line, detail) = SettingsGroup.row(
                title: tile.name, description: tile.detail,
                control: ConnectorSetupParts.line([ConnectorSetupParts.line(spacing: 5, [row.dot, row.word]), row.button]))
            ConnectorSetupParts.shorten(detail)
            let icon = ConnectorIcon.element(tile.name, presetID: tile.id, sources: tile.id == "gmail" ? .google : nil, size: 30)
            places[SettingsSearch.Anchor.setUp(tile.id)] = group.append(
                ConnectorIcon.leading(icon, line, spacing: 12), separatorInset: 42)
        }
        group.view.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        view.children.append(group.view)
        show(tiles)
    }

    func show(_ tiles: [ConnectorSetupTile]) {
        for tile in tiles {
            guard let row = rows[tile.id] else { continue }
            row.dot.fill = (tile.isDone ? SidebarStyle.green : WindowsTheme.tertiaryText).brush
            row.word.text = tile.status
            row.button.content = tile.action
            try? AutomationProperties.setName(row.button, "\(tile.name), \(tile.action)")
        }
    }
}

@MainActor
final class ConnectorImportList {
    let view = StackPanel()
    var onSetUp: @MainActor (ConnectorPreset) -> Void = { _ in }
    var onReview: @MainActor (ConnectorProgramDraft) -> Void = { _ in }
    private let center: ConnectorCenter
    private let rows = Border()
    private let problem = ConnectorSetupParts.problem()
    private var shown: [ConnectorImportSuggestion]?
    private var place = NewPlace()

    init(center: ConnectorCenter) {
        self.center = center
        view.spacing = 4
        view.margin = Thickness(left: 0, top: 16, right: 0, bottom: 0)
        let title = ConnectorSetupParts.smallHeading(L10n.string("You use these elsewhere"))
        title.verticalAlignment = .center
        let hide = ConnectorSetupParts.wordButton(L10n.string("Hide")) { [weak self] in
            ShownPreferences.shared.set(true, for: ConnectorImportSuggestion.dismissedKey)
            self?.show([])
        }
        hide.foreground = WindowsTheme.secondaryText.brush
        view.children.append(ConnectorSetupParts.ending(title, [hide]))
        let explanation = SettingsGroup.text(
            L10n.string("Found in your other apps' and harnesses' settings. Connecting one here leaves those settings as they are."))
        explanation.foreground = WindowsTheme.tertiaryText.brush
        view.children.append(explanation)
        rows.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        view.children.append(rows)
        view.children.append(problem)
    }

    static func offered(in center: ConnectorCenter) -> [ConnectorImportSuggestion] {
        guard !ShownPreferences.shared.hidesConnectorOffers else { return [] }
        return center.importSuggestions.filter { suggestion in
            suggestion.preset.map { ConnectorAddDialog.offered($0, in: center) } ?? true
        }
    }

    func show(_ suggestions: [ConnectorImportSuggestion]) {
        guard suggestions != shown else { return }
        shown = suggestions
        place.appear()
        ConnectorSetupParts.show(view, when: !suggestions.isEmpty)
        ConnectorSetupParts.show(nil, in: problem)
        let list = ConnectorSetupParts.list(suggestions.map(row), inset: 30, sides: 10, radius: 10)
        list.background = nil
        rows.child = list
        QAEventLog.shared.write("connectors used elsewhere: \(suggestions.count)")
    }

    private func row(_ suggestion: ConnectorImportSuggestion) -> UIElement {
        let title: String
        let action: @MainActor () -> Void
        if case .program(let name, let server, let home) = suggestion.target {
            title = L10n.string("Review…")
            action = { [weak self] in self?.review(suggestion, name: name, server: server, home: home) }
        } else {
            title = L10n.string("Connect in Yardlet")
            action = { [weak self] in self?.connect(suggestion) }
        }
        let button = ConnectorSetupParts.wordButton(title, weight: 500) { [weak self] in
            if self?.place.takesPress == true { action() }
        }
        try? AutomationProperties.setName(button, "\(suggestion.name), \(title)")
        let (row, places) = SettingsGroup.row(title: suggestion.name, description: suggestion.places, control: button)
        ConnectorSetupParts.shorten(places)
        return ConnectorIcon.leading(ConnectorIcon.element(suggestion.name, presetID: suggestion.preset?.id, size: 20), row)
    }

    private func connect(_ suggestion: ConnectorImportSuggestion) {
        if center.connectsAtOnce(suggestion) {
            Task { await center.connect(suggestion) }
        } else if let preset = suggestion.preset {
            onSetUp(preset)
        }
    }

    private func review(_ suggestion: ConnectorImportSuggestion, name: String, server: NativeMCPServer, home: NativeMCPHome) {
        ConnectorSetupParts.show(nil, in: problem)
        let place = suggestion.foundIn.first ?? ""
        Task {
            if let launch = await Task.detached(operation: { NativeMCPLaunch.read(server, in: home) }).value {
                onReview(.imported(name: name, place: place, launch: launch))
            } else {
                ConnectorSetupParts.show(suggestion.gone(from: place), in: problem)
            }
        }
    }
}
