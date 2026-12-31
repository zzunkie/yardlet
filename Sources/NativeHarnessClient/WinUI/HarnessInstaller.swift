import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
@Observable
final class HarnessInstaller {
    enum Phase: Equatable {
        case installing
        case installed
        case failed
    }

    private(set) var phases: [HarnessKind: Phase] = [:]
    private(set) var failures: [HarnessKind: String] = [:]
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let log: QAEventLog

    private static var shared: HarnessInstaller?

    static func shared(model: AppModel, log: QAEventLog) -> HarnessInstaller {
        if let shared, shared.model === model { return shared }
        let made = HarnessInstaller(model: model, log: log)
        shared = made
        return made
    }

    private init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
#if DEBUG
        guard QABackground.isOn, let name = ProcessInfo.processInfo.environment["YARDLET_INSTALLED_QA"] else { return }
        phases[HarnessKind(rawValue: name)] = .installed
#endif
    }

    static func offersSignIn(_ phase: Phase?, _ snapshot: HarnessAccountSnapshot?) -> Bool {
        phase == .installed && snapshot?.state != .signedIn && snapshot?.canLogin != false
    }

    func install(_ option: CLIInstallOption) {
        let harness = option.harness
        guard phases[harness] != .installing else { return }
        failures[harness] = nil
        phases[harness] = .installing
        log.write("install: \(harness.rawValue) with \(option.recipe.tool)")
        Task {
            let isInstalled = await run(option)
            phases[harness] = isInstalled ? nil : .failed
            log.write("install \(isInstalled ? "finished" : "failed"): \(harness.rawValue)")
            guard isInstalled else { return }
            await model.connections.check(defaultsOf: [harness], savedOf: [harness], policy: .restart,
                                          runtimeSelections: model.runtimeSelections)
            phases[harness] = .installed
        }
    }

    private func run(_ option: CLIInstallOption) async -> Bool {
        let console: WindowsSignInConsole
        do {
            console = try WindowsInstallConsole.open(option)
        } catch {
            log.write("install window failed: \(QAEventLog.masked(error))")
            failures[option.harness] = error.localizedDescription
            return false
        }
        while !console.hasEnded { try? await Task.sleep(for: .seconds(1)) }
        let runtimes = model.runtimeSelections
        if runtimes.selectedURL(for: option.harness) == nil { runtimes.selectAutomatic(for: option.harness) }
        await runtimes.findNewest()
        let isFound = runtimes.selectedURL(for: option.harness) != nil
        failures[option.harness] = WindowsInstallConsole.failure(of: option.harness, exitCode: console.exitCode, isFound: isFound)
        return isFound
    }
}

@MainActor
enum HarnessInstallDialog {
    private static let width: Double = 476

    static func show(_ descriptor: HarnessDescriptor, options: [CLIInstallOption], in owner: FrameworkElement,
                     install: @escaping @MainActor (CLIInstallOption) -> Void) {
        let title = L10n.format("Install %@", descriptor.displayName)
        let dialog = AccountDialogs.dialog(title: title, in: owner)
        let heading = TextBlock()
        heading.text = title
        heading.verticalAlignment = .center
        dialog.title = ConversationStyle.row([HarnessIcon.tile(for: descriptor.id, size: 32), heading], spacing: 12)
        try? AutomationProperties.setName(dialog, title)
        let content = StackPanel()
        content.spacing = 14
        content.width = ContentDialog.width(width, over: owner.xamlRoot)
        content.children.append(AccountDialogs.words(options.isEmpty
            ? L10n.format("Install %@ by following its official guide.", descriptor.displayName)
            : L10n.string("Yardlet runs this official command in a terminal window. You can answer its questions there, and closing the window stops it.")))
        if let bash = WindowsGitBash.need(of: descriptor.id), bash.isUrgent { content.children.append(AccountDialogs.words(bash.words)) }
        var chosen = options.first
        if let first = options.first {
            let (box, command) = commandBox(first)
            if options.count > 1 {
                content.children.append(choices(options) { option in
                    chosen = option
                    show(option, in: command)
                })
            }
            content.children.append(box)
            dialog.primaryButtonText = L10n.string("Install")
            dialog.defaultButton = .primary
        }
        let guide = SettingsGroup.button(L10n.string("Installation guide")) { _ = WindowsBrowser.open(descriptor.websiteURL) }
        content.children.append(guide)
        dialog.content = content
        dialog.closeButtonText = L10n.string("Cancel")
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary, let chosen else { return }
            install(chosen)
        }
    }

    private static func choices(_ options: [CLIInstallOption],
                                choose: @escaping @MainActor (CLIInstallOption) -> Void) -> StackPanel {
        let label = SettingsGroup.text(L10n.string("Install with"))
        label.verticalAlignment = .center
        let tools = ChoiceSegments.make(named: L10n.string("Install with"), options: options.map { ($0.id, $0.title) },
                                        selected: options.first?.id ?? "") { id in
            if let option = options.first(where: { $0.id == id }) { choose(option) }
        }
        return ConversationStyle.row([label, tools], spacing: 12)
    }

    private static func commandBox(_ option: CLIInstallOption) -> (box: Border, command: TextBlock) {
        let command = SettingsGroup.text("", selectable: true)
        command.fontFamily = ConversationStyle.codeFont()
        show(option, in: command)
        let box = Border()
        box.background = WindowsTheme.input.brush
        box.borderBrush = WindowsTheme.separator.brush
        box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        box.cornerRadius = ConversationStyle.corners(SettingsStyle.rowCornerRadius)
        box.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
        box.child = command
        return (box, command)
    }

    private static func show(_ option: CLIInstallOption, in command: TextBlock) {
        command.text = option.commandText
        try? AutomationProperties.setName(command, L10n.string("Command") + ": " + option.commandText)
    }
}
