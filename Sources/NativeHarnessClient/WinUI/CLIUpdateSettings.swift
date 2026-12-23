import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class CLIUpdateSettings {
    let view = StackPanel()
    private let model: AppModel
    private let log: QAEventLog
    private let setting: CatalogSettingRows
    private let list = Border()
    private var entries: [CLIUpdateEntry] = []
    private var shown: State?
    private var isShown = false
    private var generation = 0

    private struct State: Equatable {
        var isAutomatic: Bool
        var lastCheck: Date?
        var rows: [CLIUpdateEntry.State]
    }

    init(model: AppModel, log: QAEventLog, context: @escaping @MainActor () -> YardletSettingsContext) {
        self.model = model
        self.log = log
        setting = CatalogSettingRows([.cliAutomaticUpdates], log: log, context: context)
        view.spacing = SettingsStyle.groupSpacing
        view.children.append(setting.view)
        view.children.append(list)
        view.loaded.addHandler { [weak self] _, _ in self?.appear() }
        view.unloaded.addHandler { [weak self] _, _ in self?.disappear() }
    }

    var places: [String: FrameworkElement] {
        setting.places.merging([SettingsSearch.Anchor.cliVersions: entries.first?.view ?? list]) { first, _ in first }
    }

    private func appear() {
        guard !isShown else { return }
        isShown = true
        shown = nil
        follow()
        Task { await model.runtimeSelections.findNewest() }
    }

    private func disappear() {
        isShown = false
        generation += 1
    }

    private func follow() {
        guard isShown else { return }
        generation += 1
        let current = generation
        let state = withObservationTracking { self.state() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard state != shown else { return }
        shown = state
        draw(state)
    }

    private func state() -> State? {
        model.cliUpdates.map { center in
            State(isAutomatic: center.isAutoUpdateEnabled, lastCheck: center.lastCheckAll, rows: center.rows.map { row in
                CLIUpdateEntry.State(
                    harness: row.harness,
                    text: CLIUpdateRowPresentation(row: row, held: center.heldVersion(for: row.harness)),
                    isWorking: row.phase != .idle && row.phase != .waitingForTasks,
                    newer: model.runtimeSelections.newerInstalls[row.harness])
            })
        }
    }

    private func draw(_ state: State?) {
        setting.refresh()
        setting.note(state?.lastCheck.map { CLIUpdateRowPresentation.checkedText($0) }, for: .cliAutomaticUpdates)
        guard let state else {
            entries = []
            list.child = ConversationStyle.spinner()
            return
        }
        log.write("settings cli updates: " + state.rows.map {
            "\($0.harness.rawValue) \($0.text.versions), \($0.text.method), \($0.text.status ?? "")"
        }.joined(separator: "; "))
        guard !state.rows.isEmpty else {
            entries = []
            list.child = SettingsGroup([SettingsGroup.text(L10n.string("No harness CLI is installed."))]).view
            return
        }
        if entries.map(\.harness) != state.rows.map(\.harness) {
            entries = state.rows.map { makeEntry($0.harness) }
            let group = SettingsGroup()
            for entry in entries {
                group.append(entry.view, separatorInset: CLIUpdateEntry.logoSize + CLIUpdateEntry.spacing)
            }
            list.child = group.view
        }
        for (entry, row) in zip(entries, state.rows) { entry.show(row) }
    }

    private func makeEntry(_ harness: HarnessKind) -> CLIUpdateEntry {
        CLIUpdateEntry(harness, check: { [weak self] in
            guard let center = self?.model.cliUpdates else { return }
            Task { await center.check(harness) }
        }, useNewest: { [weak self] in
            guard let model = self?.model else { return }
            model.runtimeSelections.useNewest(for: harness)
            Task { await model.cliUpdates?.check(harness) }
        })
    }
}

@MainActor
final class CLIUpdateEntry {
    struct State: Equatable {
        var harness: HarnessKind
        var text: CLIUpdateRowPresentation
        var isWorking: Bool
        var newer: RuntimeSelectionStore.Install?
    }

    static let logoSize: Double = 28
    static let spacing: Double = 12
    let harness: HarnessKind
    let view = Grid()
    private let method = SettingsGroup.text("")
    private let versions = SettingsGroup.text("")
    private let status = SettingsGroup.text("")
    private let newer = Grid()
    private let newerWords = SettingsGroup.text("")
    private let useButton: Button
    private let checkButton: Button
    private let progress = Border()

    init(_ harness: HarnessKind, check: @escaping @MainActor () -> Void, useNewest: @escaping @MainActor () -> Void) {
        self.harness = harness
        useButton = Self.button(L10n.string("Use This Version"), action: useNewest)
        checkButton = Self.button(L10n.string("Check for Updates"), action: check)
        view.columnSpacing = Self.spacing
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        if let logo = HarnessIcon.element(for: harness, size: Self.logoSize) {
            logo.verticalAlignment = .top
            view.children.append(logo)
        }
        let words = StackPanel()
        words.spacing = 3
        words.children.append(SettingsGroup.text(harness.displayName, isTitle: true))
        for line in [method, versions, status] { words.children.append(line) }
        newer.columnSpacing = 8
        SidebarStyle.columns(newer, [SidebarStyle.star, SidebarStyle.auto])
        newerWords.verticalAlignment = .center
        newer.children.append(newerWords)
        try? Grid.setColumn(useButton, 1)
        newer.children.append(useButton)
        words.children.append(newer)
        try? Grid.setColumn(words, 1)
        view.children.append(words)
        progress.child = ConversationStyle.spinner()
        progress.verticalAlignment = .top
        progress.margin = Thickness(left: 0, top: 5, right: 0, bottom: 0)
        try? Grid.setColumn(progress, 2)
        view.children.append(progress)
        checkButton.verticalAlignment = .top
        try? AutomationProperties.setName(checkButton, L10n.format("Check %@ for updates", harness.displayName))
        try? Grid.setColumn(checkButton, 3)
        view.children.append(checkButton)
    }

    func show(_ state: State) {
        method.text = state.text.method
        versions.text = state.text.versions
        status.text = state.text.status ?? ""
        status.visibility = state.text.status == nil ? .collapsed : .visible
        status.foreground = (state.text.isWarning ? ComposerParts.orange : WindowsTheme.secondaryText).brush
        newer.visibility = state.newer == nil ? .collapsed : .visible
        if let install = state.newer {
            newerWords.text = CLIUpdateRowPresentation.newerInstallText(install, harness: harness)
            try? AutomationProperties.setName(useButton, L10n.format("Use %1$@ %2$@", harness.displayName, install.version))
        }
        progress.visibility = state.isWorking ? .visible : .collapsed
        useButton.isEnabled = !state.isWorking
        checkButton.isEnabled = !state.isWorking
    }

    private static func button(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.grayButton(title, action: action)
        button.fontSize = SettingsStyle.detailFontSize
        button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        return button
    }
}
