import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class CLIUpdateSettings {
    let view = StackPanel()
    private let source: Source
    private let log: QAEventLog
    private let setting: CatalogSettingRows
    private let list = Border()
    private var entries: [CLIUpdateEntry] = []
    private var shown: State?
    private var isShown = false
    private var generation = 0

    struct State: Equatable {
        var isAutomatic: Bool
        var isEditable = true
        var lastCheck: Date?
        var rows: [CLIUpdateEntry.State]
    }

    struct Source {
        var state: @MainActor () -> State?
        var appear: @MainActor () -> Void = {}
        var check: @MainActor (HarnessKind) -> Void
        var useNewest: @MainActor (HarnessKind) -> Void

        @MainActor
        static func app(_ model: AppModel) -> Self {
            Self(state: { state(of: model) }, appear: { Task { await model.runtimeSelections.findNewest() } },
                 check: { harness in
                Task { await model.cliUpdates?.check(harness) }
            }, useNewest: { harness in
                model.runtimeSelections.useNewest(for: harness)
                Task { await model.cliUpdates?.check(harness) }
            })
        }

        @MainActor
        private static func state(of model: AppModel) -> State? {
            model.cliUpdates.map { center in
                State(isAutomatic: center.isAutoUpdateEnabled, lastCheck: center.lastCheckAll, rows: center.rows.map { row in
                    let text = CLIUpdateRowPresentation(row: row, held: center.heldVersion(for: row.harness))
                    let newer = model.runtimeSelections.newerInstalls[row.harness]
                    return CLIUpdateEntry.State(
                        harness: row.harness, method: text.method, versions: text.versions, status: text.status,
                        isWarning: text.isWarning, isWorking: row.phase != .idle && row.phase != .waitingForTasks,
                        newerVersion: newer?.version,
                        newerWords: newer.map { CLIUpdateRowPresentation.newerInstallText($0, harness: row.harness) })
                })
            }
        }
    }

    convenience init(model: AppModel, log: QAEventLog, context: @escaping @MainActor () -> YardletSettingsContext) {
        self.init(source: .app(model), rows: .app(context), log: log)
    }

    init(source: Source, rows: SettingRowSource, log: QAEventLog) {
        self.source = source
        self.log = log
        setting = CatalogSettingRows([.cliAutomaticUpdates], log: log, source: rows)
        view.spacing = SettingsStyle.groupSpacing
        view.children.append(setting.view)
        view.children.append(list)
        view.loaded.addHandler { [weak self] _, _ in self?.appear() }
        view.onLeavingPage { [weak self] in self?.disappear() }
    }

    var places: [String: FrameworkElement] {
        setting.places.merging([SettingsSearch.Anchor.cliVersions: entries.first?.view ?? list]) { first, _ in first }
    }

    private func appear() {
        guard !isShown else { return }
        isShown = true
        shown = nil
        follow()
        source.appear()
    }

    private func disappear() {
        isShown = false
        generation += 1
    }

    private func follow() {
        guard isShown else { return }
        generation += 1
        let current = generation
        let state = withObservationTracking { source.state() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard state != shown else { return }
        shown = state
        draw(state)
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
            "\($0.harness.rawValue) \($0.versions), \($0.method), \(QAEventLog.masked($0.status ?? ""))"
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
        for (entry, row) in zip(entries, state.rows) { entry.show(row, isEditable: state.isEditable) }
    }

    private func makeEntry(_ harness: HarnessKind) -> CLIUpdateEntry {
        CLIUpdateEntry(harness, check: { [weak self] in self?.source.check(harness) },
                       useNewest: { [weak self] in self?.source.useNewest(harness) })
    }
}

@MainActor
final class CLIUpdateEntry {
    struct State: Equatable {
        var harness: HarnessKind
        var method: String
        var versions: String
        var status: String?
        var isWarning: Bool
        var isWorking: Bool
        var newerVersion: String?
        var newerWords: String?
    }

    static let logoSize: Double = 28
    static let spacing: Double = 12
    let harness: HarnessKind
    let view = Grid()
    private let method = SettingsGroup.text("")
    private let versions = ConversationStyle.steady(SettingsGroup.text(""))
    private let status = SettingsGroup.text("")
    private let newer = Grid()
    private let newerWords = SettingsGroup.text("")
    private let useButton: Button
    private let checkButton: Button
    private let progress = ConversationStyle.spinner()

    init(_ harness: HarnessKind, check: @escaping @MainActor () -> Void, useNewest: @escaping @MainActor () -> Void) {
        self.harness = harness
        useButton = Self.button(L10n.string("Use This Version"), action: useNewest)
        checkButton = Self.button(L10n.string("Check for Updates"), action: check)
        view.columnSpacing = Self.spacing
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star])
        let logo = HarnessIcon.tile(for: harness, size: Self.logoSize)
        logo.verticalAlignment = .top
        view.children.append(logo)
        let words = StackPanel()
        words.spacing = 3
        words.children.append(SettingsGroup.text(harness.displayName, isTitle: true))
        for line in [method, versions, status] { words.children.append(line) }
        newer.columnSpacing = 8
        newer.horizontalAlignment = .left
        SidebarStyle.columns(newer, [SidebarStyle.star, SidebarStyle.auto])
        newerWords.verticalAlignment = .center
        newer.children.append(newerWords)
        try? Grid.setColumn(useButton, 1)
        newer.children.append(useButton)
        SettingsGroup.wrapControl(of: newer, leastWords: 80)
        words.children.append(newer)
        progress.verticalAlignment = .top
        progress.margin = Thickness(left: 0, top: 5, right: 0, bottom: 0)
        checkButton.verticalAlignment = .top
        try? AutomationProperties.setName(checkButton, L10n.format("Check %@ for updates", harness.displayName))
        let checking = ConversationStyle.row([progress, checkButton], spacing: Self.spacing)
        try? Grid.setColumn(checking, 1)
        let main = Grid()
        main.columnSpacing = Self.spacing
        SidebarStyle.columns(main, [SidebarStyle.star, SidebarStyle.auto])
        main.children.append(words)
        main.children.append(checking)
        SettingsGroup.wrapControl(of: main)
        try? Grid.setColumn(main, 1)
        view.children.append(main)
    }

    func show(_ state: State, isEditable: Bool) {
        WholeWords.show(state.method, in: method)
        WholeWords.show(state.versions, in: versions)
        WholeWords.show(state.status ?? "", in: status)
        status.visibility = state.status == nil ? .collapsed : .visible
        status.foreground = (state.isWarning ? ComposerParts.orange : WindowsTheme.secondaryText).brush
        newer.visibility = state.newerWords == nil ? .collapsed : .visible
        if let words = state.newerWords {
            WholeWords.show(words, in: newerWords)
            try? AutomationProperties.setName(
                useButton, L10n.format("Use %1$@ %2$@", harness.displayName, state.newerVersion ?? ""))
        }
        ConnectorSetupParts.show(progress, when: state.isWorking)
        for button in [useButton, checkButton] {
            button.isEnabled = isEditable
            PressUnderWay.show(state.isWorking, on: button)
        }
    }

    private static func button(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = SettingsGroup.button(title) {}
        button.click.addHandler { sender, _ in
            if let button = sender as? Button, !PressUnderWay.isUnderWay(button) { action() }
        }
        return button
    }
}
