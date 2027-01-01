import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ScheduleRunChoices: ScheduleRunRows {
    struct Picks: Equatable {
        var place: ScheduleDraft.Place
        var harness: HarnessKind?
        var accountID: String?
        var modelChoice: NewTaskModelChoice?
        var browserProfile: String?
        var folder: URL?

        init(_ draft: ScheduleDraft, projects: [Project]) {
            place = draft.place
            harness = draft.harness
            accountID = draft.accountID
            modelChoice = draft.modelChoice
            browserProfile = draft.browserProfile
            switch draft.place {
            case let .project(id): folder = projects.first { $0.id == id }?.primaryRoot
            case let .folder(path): folder = URL(filePath: path, directoryHint: .isDirectory)
            case .chat: folder = nil
            }
        }
    }

    private struct Shown: Equatable {
        var picks: Picks
        var accounts: [Option]
        var account: String
        var options: ComposerSessionOptions?
        var profiles: [Option]
        var question: ComposerPermissionSlot.Confirmation?
    }

    struct Option: Equatable {
        var value: String
        var title: String
    }

    private struct Choices: Equatable {
        var options: [Option]
        var selected: String
    }

    static let shared = "shared"

    let view = StackPanel()
    var onPick: (Picks) -> Void = { _ in }

    private let model: AppModel
    private let log: QAEventLog
    private let chips = ComposerOptionChips()
    private let account = Border()
    private let settings = WrappingRow(spacing: 4)
    private let question = Border()
    private let profile = Border()
    private var rows: [FrameworkElement] = []
    private var picks: Picks
    private var shown: Shown?
    private var drawn: [String: Choices] = [:]
    private var drawnQuestion: ComposerPermissionSlot.Confirmation?
    private var asked: (confirmation: ComposerPermissionSlot.Confirmation, accept: @MainActor () -> Void)?
    private var generation = 0
    private var isClosed = false

    init(model: AppModel, picks: Picks, log: QAEventLog) {
        self.model = model
        self.picks = picks
        self.log = log
        view.spacing = 8
        rows = [ScheduleEditorDialog.row(L10n.string("Account"), account),
                ScheduleEditorDialog.row(L10n.string("Model"), settings.view),
                question,
                ScheduleEditorDialog.row(L10n.string("Browser profile"), profile)]
        settings.view.horizontalAlignment = .stretch
        for row in rows { view.children.append(row) }
        chips.place = .schedule
        chips.redraw = { [weak self] in self?.draw() }
        chips.choose = { [weak self] id, value, _ in self?.apply(value, to: id) }
        chips.prepare = { [weak self] in await self?.readModels() }
        chips.confirm = { [weak self] confirmation, accept in
            self?.asked = (confirmation, accept)
            self?.draw()
        }
        follow()
        readDefaults()
    }

    func show(_ picks: Picks) {
        guard picks != self.picks else { return }
        self.picks = picks
        asked = nil
        follow()
        readDefaults()
    }

    func close() {
        isClosed = true
        chips.leaveTask()
    }

    static func profiles(_ named: [(id: UUID, name: String)]) -> [Option] {
        [Option(value: shared, title: L10n.string("Shared"))]
            + named.map { Option(value: $0.id.uuidString, title: $0.name) }
            + [Option(value: "temporary", title: L10n.string("Private"))]
    }

    static func shownProfile(_ stored: String?, among options: [Option]) -> Option? {
        options.first { $0.value == stored } ?? options.first { $0.value == shared }
    }

    private var connection: ProviderConnection? {
        guard let harness = picks.harness else { return nil }
        guard let id = picks.accountID else { return model.connections.selected(for: harness) }
        return model.connections.connections(for: harness).first { $0.id == id }
    }

    private func optionsNow() -> ComposerSessionOptions? {
        picks.harness.map { harness in
            ComposerSessionOptionsProjection.newTask(harness: harness, choice: picks.modelChoice,
                                                     catalogs: model.modelCatalogs, connection: connection,
                                                     workspaceURL: picks.folder)
        }
    }

    private func toShow() -> Shown {
        let accounts = picks.harness.map { model.connections.scheduleAccounts(for: $0, saved: picks.accountID) } ?? []
        let named = AppBrowser.isAvailable ? AppBrowser.shared.profiles.namedProfiles : []
        return Shown(
            picks: picks, accounts: accounts.map { Option(value: $0.id, title: $0.title) },
            account: picks.harness.map {
                picks.accountID ?? model.connections.selection[$0] ?? AccountChoice.nativeID(for: $0)
            } ?? "",
            options: optionsNow(),
            profiles: AppBrowser.isAvailable ? Self.profiles(named.map { (id: $0.id, name: $0.name) }) : [],
            question: asked?.confirmation)
    }

    private func follow() {
        generation += 1
        let current = generation
        let next = withObservationTracking { toShow() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isClosed, self.generation == current else { return }
                self.follow()
            }
        }
        chips.showInPicker(next.options)
        if next != shown { draw() }
    }

    private func draw() {
        guard !chips.holdsForMenu(optionsNow()) else { return }
        let next = toShow()
        shown = next
        rows[0].visibility = next.accounts.isEmpty ? .collapsed : .visible
        offer(Choices(options: next.accounts, selected: next.account), in: account,
              named: L10n.string("Account")) { [weak self] value in
            self?.log.write("schedule editor: account chosen")
            self?.pick { $0.accountID = value }
        }
        let controls = next.options.map { chips.trailing($0) + chips.leading($0) } ?? []
        rows[1].visibility = controls.isEmpty ? .collapsed : .visible
        settings.fill(controls.compactMap { $0 as? FrameworkElement })
        if next.question != drawnQuestion { drawQuestion(next.question) }
        rows[3].visibility = next.profiles.isEmpty ? .collapsed : .visible
        let chosen = Self.shownProfile(next.picks.browserProfile, among: next.profiles)?.value ?? ""
        offer(Choices(options: next.profiles, selected: chosen), in: profile,
              named: L10n.string("Browser profile")) { [weak self] value in
            self?.pick { $0.browserProfile = value == Self.shared ? nil : value }
        }
    }

    private func drawQuestion(_ asked: ComposerPermissionSlot.Confirmation?) {
        let isAsked = drawnQuestion == nil
        drawnQuestion = asked
        if asked == nil { KeptKeyboard.handOn(from: question, to: KeptKeyboard.controls(in: settings.view).first) }
        KeptKeyboard.keep(in: question) {
            question.child = asked.map { Self.question($0) { [weak self] in self?.answer($0) }.view }
        }
        question.visibility = asked == nil ? .collapsed : .visible
        if isAsked, let asked { Self.say(asked, from: question) }
    }

    private func offer(_ choices: Choices, in place: Border, named name: String,
                       pick: @escaping @MainActor (String) -> Void) {
        guard choices != drawn[name] else { return }
        drawn[name] = choices
        KeptKeyboard.keep(in: place) {
            place.child = choices.options.isEmpty ? nil : SettingsGroup.picker(
                named: name, options: choices.options.map { (value: $0.value, title: $0.title) },
                selected: choices.selected) { [weak self] value in
                self?.drawn[name]?.selected = value
                pick(value)
            }
        }
    }

    static func question(_ confirmation: ComposerPermissionSlot.Confirmation,
                         answer: @escaping @MainActor (Bool) -> Void) -> (view: UIElement, cancel: Button) {
        let box = Border()
        box.background = WindowsTheme.subtleFill.brush
        box.cornerRadius = CornerRadius(topLeft: 8, topRight: 8, bottomRight: 8, bottomLeft: 8)
        box.padding = Thickness(left: 12, top: 10, right: 12, bottom: 12)
        let stack = StackPanel()
        stack.spacing = 8
        stack.children.append(SettingsGroup.text(confirmation.title, isTitle: true))
        stack.children.append(SettingsGroup.text(confirmation.message))
        let cancel = SettingsGroup.button(L10n.string("Cancel")) { answer(false) }
        stack.children.append(ConversationStyle.row([
            SettingsGroup.button(confirmation.confirm) { answer(true) }, cancel,
        ], spacing: 8))
        box.child = stack
        return (box, cancel)
    }

    static func say(_ confirmation: ComposerPermissionSlot.Confirmation, from place: UIElement) {
        ScreenReader.say("\(confirmation.title)\n\(confirmation.message)", from: place)
    }

    private func answer(_ accepts: Bool) {
        let accept = asked?.accept
        asked = nil
        log.write("schedule editor: \(accepts ? "confirmed" : "kept the permissions")")
        if accepts { accept?() }
        draw()
    }

    private func pick(_ change: (inout Picks) -> Void) {
        var next = picks
        change(&next)
        guard next != picks else { return }
        let readsAgain = next.accountID != picks.accountID
        picks = next
        asked = nil
        onPick(next)
        follow()
        if readsAgain { readDefaults() }
    }

    private func apply(_ value: String, to settingID: String) {
        guard let harness = picks.harness else { return }
        switch AppModelRemoteBridge.choosing([settingID: value], harness: harness, from: picks.modelChoice, model: model,
                                             connection: connection, folder: picks.folder, allowsConfirmed: true) {
        case let .success(chosen):
            log.write("schedule editor: \(settingID) \(value)")
            pick { $0.modelChoice = chosen }
        case let .failure(error):
            log.write("schedule editor: \(settingID) refused, \(error.message)")
            draw()
        }
    }

    private func readModels() async {
        guard let harness = picks.harness, let runtime = model.runtimeSelections.selectedURL(for: harness) else { return }
        await model.refreshModelsIfStale(harness: harness, runtimeURL: runtime, connection: connection,
                                         workspaceURL: picks.folder)
    }

    private func readDefaults() {
        guard let harness = picks.harness else { return }
        let connection = connection
        let folder = picks.folder
        Task { [weak self] in
            await self?.model.modelCatalogs.refreshDefaults(for: harness, connection: connection, workspaceURL: folder)
        }
    }
}
