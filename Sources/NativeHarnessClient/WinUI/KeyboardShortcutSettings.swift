import Foundation
import Observation
import UWP
import WinUI

extension WindowsShortcutPreferences {
    @MainActor
    static func follow(_ draw: @escaping @MainActor () -> Bool) {
        guard draw() else { return }
        withObservationTracking { _ = shared.table } onChange: {
            Task { @MainActor in follow(draw) }
        }
    }
}

@MainActor
@Observable
final class WindowsShortcutEditor {
    enum Edit: Equatable {
        case recording
        case conflict(WindowsKeyChord, [WindowsShortcut])
        case refused(String)
    }

    @ObservationIgnored let preferences: WindowsShortcutPreferences
    @ObservationIgnored var send: @MainActor () -> SendShortcut = { ComposerSendKeys.shared.choice.keys }
    private(set) var selection: WindowsShortcut?
    private(set) var edit: Edit = .recording
    var confirmsRestore = false

    init(preferences: WindowsShortcutPreferences = .shared) {
        self.preferences = preferences
    }

    var isRecording: Bool { selection != nil && edit == .recording }

    func start(_ command: WindowsShortcut) {
        selection = command
        edit = .recording
        confirmsRestore = false
    }

    func cancel() {
        selection = nil
        edit = .recording
        confirmsRestore = false
    }

    func record(_ chord: WindowsKeyChord) {
        guard let selection else { return }
        if chord == WindowsKeyChord(WindowsKeyChord.escape) { return cancel() }
        set(chord, for: selection)
    }

    func set(_ chord: WindowsKeyChord?, for command: WindowsShortcut, replacing confirmed: [WindowsShortcut] = []) {
        let table = preferences.table
        switch table.proposal(chord, for: command, send: send()) {
        case let .conflicts(commands) where Set(commands) != Set(confirmed):
            if let chord { edit = .conflict(chord, commands) }
        case let .refused(reason):
            edit = .refused(reason)
        case .ready, .conflicts:
            preferences.save(table.assigning(chord, to: command, send: send(), replacing: confirmed))
            cancel()
        }
    }

    func restore(_ command: WindowsShortcut) {
        set(command.defaults(send: send()).first, for: command)
    }

    func restoreAll() {
        preferences.save(WindowsShortcutTable())
        cancel()
    }
}

@MainActor
final class KeyboardShortcutSettings {
    private let head = StackPanel()
    private let view = StackPanel()
    var page: SettingsPage { SettingsPage(body: view, head: head) }
    private let editor = WindowsShortcutEditor()
    private let log: QAEventLog
    private let search = TextBox()
    private let restoreAll = SettingsGroup.button(L10n.string("Restore all")) {}
    private let confirm = StackPanel()
    private let nothing = SettingsGroup.text(L10n.string("No matching commands"))
    private let groups = StackPanel()
    private var rows: [WindowsShortcut: ShortcutSettingRow] = [:]
    private var holders: [Border] = []
    private var listed: [WindowsShortcut] = []
    private let fixed = FixedKeyRows()
    private var generation = 0

    init(log: QAEventLog) {
        self.log = log
        head.spacing = 12
        let top = Grid()
        top.columnSpacing = 8
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto])
        search.textChanged.addHandler { [weak self] _, _ in
            self?.editor.cancel()
            self?.list()
        }
        top.children.append(SearchRow.style(search, words: L10n.string("Search commands"),
                                            height: SettingsStyle.headControlHeight, cornerRadius: SettingsStyle.headSearchRadius))
        restoreAll.click.addHandler { [weak self] _, _ in
            self?.editor.cancel()
            self?.editor.confirmsRestore = true
        }
        try? Grid.setColumn(restoreAll, 1)
        top.children.append(restoreAll)
        head.children.append(top)

        confirm.spacing = 8
        confirm.children.append(ShortcutSettingRow.words(L10n.string("Restore all customized shortcuts to their defaults?")))
        let restore: @MainActor () -> Void = { [weak self] in
            self?.editor.restoreAll()
            self?.log.write("shortcuts: all restored")
        }
        let cancel: @MainActor () -> Void = { [weak self] in self?.editor.cancel() }
        confirm.children.append(ShortcutSettingRow.buttons([
            (L10n.string("Restore defaults"), restore), (L10n.string("Cancel"), cancel)
        ]))
        head.children.append(confirm)
        view.children.append(nothing)
        view.children.append(groups)
        view.children.append(fixed.view)
        view.onLeavingPage { [weak self] in
            guard let self else { return }
            editor.cancel()
            TaskKeys.recorders[ObjectIdentifier(self)] = nil
        }
        for command in WindowsShortcut.all { rows[command] = ShortcutSettingRow(command, editor: editor) }
        list()
        follow()
    }

    static var searchItems: [SettingsSearchItem] {
        WindowsShortcut.all.map { command in
            SettingsSearchItem(id: "command:\(command.id)", kind: .command,
                               destination: SettingsDestination(.keyboardShortcuts, shortcutQuery: command.title),
                               title: command.title,
                               words: [command.definition.title, command.scope.rawValue, command.scope.title])
        } + WindowsFixedKey.allCases.filter { $0.keys(in: WindowsShortcutPreferences.shared.table) != nil }.map { key in
            SettingsSearchItem(id: "command:\(key.id)", kind: .command,
                               destination: SettingsDestination(.keyboardShortcuts, shortcutQuery: key.name),
                               title: key.name, words: key.searchWords)
        }
    }

    func search(_ query: String) {
        search.text = query
    }

    private func list() {
        let query = search.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let table = editor.preferences.table, send = editor.send()
        let found = WindowsShortcut.all.filter { command in
            query.isEmpty || [command.title, command.definition.title, command.scope.title, table.allKeys(for: command, send: send) ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        let findsFixed = fixed.show(query, in: table)
        nothing.visibility = found.isEmpty && !findsFixed ? .visible : .collapsed
        guard found != listed else { return }
        listed = found
        for holder in holders { holder.child = nil }
        holders = []
        groups.children.clear()
        for scope in WindowsShortcut.Scope.allCases {
            let commands = found.filter { $0.scope == scope }
            guard !commands.isEmpty else { continue }
            let title = SettingsGroup.groupTitle(scope.title)
            title.margin = Thickness(left: 0, top: 12, right: 0, bottom: SettingsStyle.groupTitleSpacing)
            groups.children.append(title)
            let group = SettingsGroup(isCard: false)
            for command in commands {
                if let row = rows[command] { holders.append(group.append(row.view, padding: 8)) }
            }
            groups.children.append(group.view)
        }
    }

    private func follow() {
        generation += 1
        let current = generation
        let (table, send, selection, edit, confirms) = withObservationTracking {
            (editor.preferences.table, editor.send(), editor.selection, editor.edit, editor.confirmsRestore)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        _ = fixed.show(search.text.trimmingCharacters(in: .whitespacesAndNewlines), in: table)
        restoreAll.isEnabled = !table.overrides.isEmpty
        if !confirms { KeptKeyboard.handOn(from: confirm, to: restoreAll.isEnabled ? restoreAll : search) }
        confirm.visibility = confirms ? .visible : .collapsed
        for (command, row) in rows {
            row.show(keys: table.allKeys(for: command, send: send), isCustomized: table.isCustomized(command),
                     edit: command == selection ? edit : nil)
        }
        let record: @MainActor (WindowsKeyChord) -> Void = { [weak self] chord in
            self?.log.write("shortcut recorded: \(chord.displayText)")
            self?.editor.record(chord)
        }
        TaskKeys.recorders[ObjectIdentifier(self)] = editor.isRecording
            ? .init(window: TaskKeys.window(of: view), record: record) : nil
    }
}

@MainActor
final class FixedKeyRows {
    struct Row: Equatable {
        var name: String
        var keys: String
    }

    let view = StackPanel()
    private var shown: [Row] = []

    init() {
        view.visibility = .collapsed
    }

    nonisolated static func found(_ query: String, in table: WindowsShortcutTable) -> [Row] {
        WindowsFixedKey.allCases.compactMap { key in
            guard let keys = key.keys(in: table), query.isEmpty || ([key.name, keys] + key.searchWords)
                .contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { return nil }
            return Row(name: key.name, keys: keys)
        }
    }

    func show(_ query: String, in table: WindowsShortcutTable) -> Bool {
        let rows = Self.found(query, in: table)
        guard rows != shown else { return !rows.isEmpty }
        shown = rows
        view.children.clear()
        view.visibility = rows.isEmpty ? .collapsed : .visible
        guard !rows.isEmpty else { return false }
        let title = SettingsGroup.groupTitle(L10n.string("Fixed keys"))
        title.margin = Thickness(left: 0, top: 12, right: 0, bottom: 2)
        view.children.append(title)
        let words = SettingsGroup.text(L10n.string("These keys can't be changed."))
        words.margin = Thickness(left: 0, top: 0, right: 0, bottom: SettingsStyle.groupTitleSpacing)
        view.children.append(words)
        let group = SettingsGroup(isCard: false)
        for row in rows { group.append(Self.line(row), padding: 8) }
        view.children.append(group.view)
        return true
    }

    private static func line(_ row: Row) -> Grid {
        let line = Grid(), name = ShortcutSettingRow.words(row.name), keys = SettingsGroup.text(row.keys)
        line.columnSpacing = 16
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.star])
        try? AutomationProperties.setName(name, row.name + ", " + row.keys)
        try? AutomationProperties.setAccessibilityView(keys, .raw)
        keys.horizontalAlignment = .right
        keys.textAlignment = .right
        try? Grid.setColumn(keys, 1)
        line.children.append(name)
        line.children.append(keys)
        ScreenReader.gather(line)
        return line
    }
}

@MainActor
final class ShortcutSettingRow {
    let view = StackPanel()
    private struct Shown: Equatable {
        var keys: String?
        var isCustomized: Bool
        var edit: WindowsShortcutEditor.Edit?
    }

    private let command: WindowsShortcut
    private let editor: WindowsShortcutEditor
    private let keys = ConversationStyle.compactButton()
    private let editing = StackPanel()
    private var shown: Shown?
    private var editingHasKeyboard = false
    private var retried = NewPlace()

    init(_ command: WindowsShortcut, editor: WindowsShortcutEditor) {
        self.command = command
        self.editor = editor
        view.spacing = 8
        ScreenReader.gather(view)
        keys.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            _ = try? self.keys.focus(.programmatic)
            self.editor.start(self.command)
        }
        let row = Grid(), name = Self.words(command.title)
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        name.verticalAlignment = .center
        row.children.append(name)
        try? Grid.setColumn(keys, 1)
        row.children.append(keys)
        view.children.append(row)
        editing.spacing = 8
        editing.visibility = .collapsed
        editing.gotFocus.addHandler { [weak self] _, _ in self?.editingHasKeyboard = true }
        editing.lostFocus.addHandler { [weak self] _, _ in self?.editingHasKeyboard = false }
        view.children.append(editing)
    }

    func show(keys text: String?, isCustomized: Bool, edit: WindowsShortcutEditor.Edit?) {
        let next = Shown(keys: text, isCustomized: isCustomized, edit: edit)
        guard next != shown else { return }
        shown = next
        let words = text ?? L10n.string("Unassigned")
        keys.content = words
        try? AutomationProperties.setName(keys, L10n.format("Change shortcut for %@", command.title) + ", " + words)
        if editingHasKeyboard { _ = try? keys.focus(.programmatic) }
        editing.children.clear()
        editing.visibility = edit == nil ? .collapsed : .visible
        if let edit { draw(edit, next) }
    }

    private func draw(_ edit: WindowsShortcutEditor.Edit, _ shown: Shown) {
        let command = command, editor = editor
        var choices: [(String, @MainActor () -> Void)] = []
        let calmly: (@escaping @MainActor () -> Void) -> @MainActor () -> Void = { act in
            { [weak self] in if self?.retried.takesPress == true { act() } }
        }
        switch edit {
        case .recording:
            announce(L10n.string("Press a shortcut"), weight: 500)
            editing.children.append(SettingsGroup.text(
                L10n.string("Esc cancels. Windows keeps shortcuts with its own logo key for itself.")))
            if shown.keys != nil { choices.append((L10n.string("Clear"), calmly { editor.set(nil, for: command) })) }
            if shown.isCustomized { choices.append((L10n.string("Restore default"), calmly { editor.restore(command) })) }
        case let .conflict(chord, commands):
            let names = commands.map { $0.scope.title + " · " + $0.title }.joined(separator: ", ")
            announce(L10n.format("%@ is assigned to %@.", chord.displayText, names))
            choices.append((L10n.string("Clear and assign"), { editor.set(chord, for: command, replacing: commands) }))
        case let .refused(reason):
            announce(reason)
            choices.append((L10n.string("Try another key"), { [weak self] in
                self?.retried.appear()
                editor.start(command)
            }))
        }
        choices.append((L10n.string("Cancel"), { editor.cancel() }))
        editing.children.append(Self.buttons(choices))
    }

    private func announce(_ words: String, weight: UInt16 = 400) {
        let text = Self.words(words, weight: weight)
        editing.children.append(text)
        ScreenReader.say(words, from: keys)
    }

    static func words(_ words: String, weight: UInt16 = 400) -> TextBlock {
        let text = SettingsGroup.text(words, isTitle: true)
        text.fontWeight = UWP.FontWeight(weight: weight)
        return text
    }

    static func buttons(_ choices: [(String, @MainActor () -> Void)]) -> StackPanel {
        WrappingRow(spacing: 8, choices.map { SettingsGroup.button($0.0, action: $0.1) }).view
    }
}
