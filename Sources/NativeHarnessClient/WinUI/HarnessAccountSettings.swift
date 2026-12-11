import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class HarnessAccountSettings {
    let view = StackPanel()
    private let model: AppModel
    private let signIn: HarnessSignIn
    private let log = QAEventLog.shared
    private var generation = 0
    private var drawn: Drawn?

    private struct Drawn: Equatable {
        var harnesses: [HarnessKind]
        var choices: [AccountChoice]
        var phases: [HarnessKind: HarnessSignIn.Phase]
        var targets: [String?]
    }

    init(model: AppModel, signIn: HarnessSignIn) {
        self.model = model
        self.signIn = signIn
        follow()
    }

    func show() {
        Task {
            for harness in Set(model.connections.connections.map(\.harness)) {
                await model.connections.inspectRegistrations(for: harness, runtimeSelections: model.runtimeSelections)
            }
            let harnesses = self.harnesses
            let choices = AccountListProjection.choices(.manage, store: model.connections, manageHarnesses: harnesses)
            await model.connections.checkList(.manage, choices: choices, manageHarnesses: harnesses,
                                              runtimeSelections: model.runtimeSelections)
        }
    }

    private var harnesses: [HarnessKind] {
        model.runtimeSelections.connectedDescriptors.map(\.id)
    }

    private func follow() {
        generation += 1
        let current = generation
        let state = withObservationTracking {
            let harnesses = self.harnesses
            return Drawn(harnesses: harnesses,
                         choices: AccountListProjection.choices(.manage, store: model.connections,
                                                                manageHarnesses: harnesses),
                         phases: signIn.phases, targets: harnesses.map { signIn.account($0)?.id })
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard state != drawn else { return }
        drawn = state
        draw(state)
    }

    private func draw(_ state: Drawn) {
        view.children.clear()
        if let empty = AccountListProjection.emptyText(.manage, choices: state.choices) {
            view.children.append(SettingsGroup([SettingsGroup.text(empty)]).view)
            return
        }
        let grouped = Dictionary(grouping: state.choices, by: \.harness)
        for harness in state.harnesses {
            guard let choices = grouped[harness], !choices.isEmpty else { continue }
            let heading = SettingsGroup.groupTitle(harness.displayName)
            if view.children.size == 0 { heading.margin = Thickness(left: 0, top: 8, right: 0, bottom: 8) }
            view.children.append(heading)
            let group = SettingsGroup()
            for choice in choices { group.append(row(choice, phase: state.phases[harness])) }
            view.children.append(group.view)
        }
        log.write("settings accounts: \(state.choices.map { "\($0.harness.rawValue) \($0.status)" }.joined(separator: ", "))")
    }

    private func row(_ choice: AccountChoice, phase: HarnessSignIn.Phase?) -> UIElement {
        let isTarget = signIn.account(choice.harness)?.id == choice.id
        var detail = [AccountListProjection.accountLine(choice), choice.status].filter { !$0.isEmpty }
            .joined(separator: " · ")
        if isTarget, let note = Self.note(phase, harness: choice.harness) { detail += "\n" + note }
        let content = StackPanel()
        content.spacing = 10
        content.children.append(SettingsGroup.row(title: choice.fullTitle, description: detail,
                                                  control: control(choice, isTarget: isTarget, phase: phase)).row)
        let metrics = choice.snapshot?.usage.filter { $0.usedFraction != nil } ?? []
        if !metrics.isEmpty {
            let bars = StackPanel()
            bars.spacing = 6
            for metric in metrics { bars.children.append(Self.usage(metric)) }
            content.children.append(bars)
        }
        return content
    }

    private func control(_ choice: AccountChoice, isTarget: Bool, phase: HarnessSignIn.Phase?) -> FrameworkElement? {
        if choice.duplicateOf != nil, let connection = choice.connection {
            return SettingsGroup.button(L10n.string("Remove from List")) { [weak self] in self?.removeDuplicate(connection) }
        }
        guard isTarget else { return nil }
        switch phase {
        case .browser?:
            return SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.signIn.cancel(choice.harness) }
        case .console?:
            return nil
        default:
            break
        }
        if AccountListProjection.offersConnect(choice, mode: .manage) {
            let button = SettingsGroup.button(L10n.string("Sign in")) { [weak self] in self?.signIn.start(choice.harness) }
            try? AutomationProperties.setName(button, L10n.format("Sign in with %@", choice.harness.displayName))
            return button
        }
        if AccountListProjection.defaultLoginActions(choice, mode: .manage).contains(.signOut) {
            let button = SettingsGroup.button(L10n.string("Sign out")) { [weak self] in self?.confirmSignOut(choice) }
            try? AutomationProperties.setName(button, L10n.format("Sign out of %@", choice.harness.displayName))
            return button
        }
        return nil
    }

    private static func note(_ phase: HarnessSignIn.Phase?, harness: HarnessKind) -> String? {
        switch phase {
        case .browser?: return L10n.format("Finish signing in to %@ in your browser.", harness.displayName)
        case .console?: return L10n.format("Finish signing in to %@ in the window that opened.", harness.displayName)
        case let .notSignedIn(reason)?: return reason
        case .signedIn?, nil: return nil
        }
    }

    private static func usage(_ metric: AccountUsageMetric) -> UIElement {
        let used = min(max(metric.usedFraction ?? 0, 0), 1)
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.pixels(150), SidebarStyle.star, SidebarStyle.pixels(170)])
        let name = SettingsGroup.text(metric.label)
        name.textTrimming = .characterEllipsis
        name.textWrapping = .noWrap
        name.verticalAlignment = .center
        row.children.append(name)
        let track = Grid()
        track.height = 6
        track.verticalAlignment = .center
        track.cornerRadius = CornerRadius(topLeft: 3, topRight: 3, bottomRight: 3, bottomLeft: 3)
        track.background = WindowsTheme.selectedFill.brush
        SidebarStyle.columns(track, [GridLength(value: used, gridUnitType: .star),
                                     GridLength(value: 1 - used, gridUnitType: .star)])
        let fill = Border()
        fill.background = (used >= 0.9 ? Self.warning : WindowsTheme.accent).brush
        track.children.append(fill)
        try? Grid.setColumn(track, 1)
        row.children.append(track)
        var words = ["\(Int((used * 100).rounded()))%"]
        if let reset = metric.resetsAt {
            words.append(L10n.format("Resets %@", reset.formatted(.relative(presentation: .named))))
        }
        let detail = SettingsGroup.text(words.joined(separator: " · "))
        detail.textWrapping = .noWrap
        detail.textTrimming = .characterEllipsis
        detail.verticalAlignment = .center
        try? Grid.setColumn(detail, 2)
        row.children.append(detail)
        try? AutomationProperties.setName(row, "\(metric.label), \(words.joined(separator: ", "))")
        return row
    }

    private static let warning = ThemeColor(light: .rgb(0.80, 0.36, 0.13), dark: .rgb(0.96, 0.58, 0.32))

    private func confirmSignOut(_ choice: AccountChoice) {
        let dialog = ContentDialog()
        dialog.title = L10n.string("Sign out?")
        dialog.content = L10n.format("Signs %@ out on this computer.", choice.fullTitle)
        dialog.primaryButtonText = L10n.string("Sign out")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.xamlRoot = view.xamlRoot
        dialog.requestedTheme = view.actualTheme
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            signIn.signOut(choice.harness)
        }
    }

    private func removeDuplicate(_ connection: ProviderConnection) {
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", model.connections.displayName(of: connection))
        dialog.content = AccountChoice.duplicateGuidance
        dialog.primaryButtonText = L10n.string("Remove from List")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.xamlRoot = view.xamlRoot
        dialog.requestedTheme = view.actualTheme
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary,
                  model.connections.duplicateOwners[connection.id] != nil else { return }
            do { try await model.connections.remove(connection, runtimeSelections: model.runtimeSelections) }
            catch { view.children.append(SettingsGroup.text(error.localizedDescription)) }
        }
    }
}
