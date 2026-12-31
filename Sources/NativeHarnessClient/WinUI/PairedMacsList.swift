import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class PairedMacsList {
    let view = StackPanel()
    var onOpen: ((String) -> Void)?
    var onRemove: ((String) -> Void)?

    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private var shown: [RemoteSavedHost] = []
    private var removing: Set<String> = []
    private var ages: [() -> Void] = []
    private let clock = PageClock()

    init(directory: RemoteHostDirectory, log: QAEventLog) {
        self.directory = directory
        self.log = log
        view.loaded.addHandler { [weak self] _, _ in self?.runClock() }
        view.unloaded.addHandler { [weak self] _, _ in self?.runClock() }
    }

    private func runClock() {
        guard view.isLoaded else { return clock.stop() }
        showAges()
        clock.start { [weak self] in self?.showAges() }
    }

    private func showAges() {
        for update in ages { update() }
    }

    private static func age(of host: RemoteSavedHost) -> String {
        host.lastConnectedAt.map { L10n.format("Last connected %@", RelativeTime.ago($0, relativeTo: Date())) }
            ?? L10n.string("Never connected")
    }

    func show(_ hosts: [RemoteSavedHost], removing: Set<String>) {
        guard hosts != shown || removing != self.removing else { return }
        shown = hosts
        self.removing = removing
        let held = KeptKeyboard(in: view)
        defer { held?.restore(in: view) }
        view.children.clear()
        ages = []
        guard !hosts.isEmpty else { return }
        view.children.append(SettingsGroup.groupTitle(L10n.string("Paired computers")))
        let group = SettingsGroup()
        for host in hosts {
            let buttons = StackPanel()
            buttons.orientation = .horizontal
            buttons.spacing = 8
            let remove = SettingsGroup.button(L10n.string("Remove…")) { [weak self] in self?.confirmRemoval(of: host) }
            try? AutomationProperties.setName(remove, L10n.format("Remove %@", host.name))
            KeptKeyboard.name(remove, "remove \(host.id)")
            buttons.children.append(remove)
            let open = SettingsGroup.button(L10n.string("Open")) { [weak self] in self?.onOpen?(host.id) }
            try? AutomationProperties.setName(open, L10n.format("Open %@", host.name))
            KeptKeyboard.name(open, "open \(host.id)")
            buttons.children.append(open)
            for button in [remove, open] { button.isEnabled = !removing.contains(host.id) }
            let (row, age) = SettingsGroup.row(title: host.name, description: Self.age(of: host), control: buttons)
            ages.append { WholeWords.show(Self.age(of: host), in: age) }
            group.append(RemoteDeviceMark.beside(row, RemoteDeviceMark.computer))
        }
        view.children.append(group.view)
    }

    private func confirmRemoval(of host: RemoteSavedHost) {
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", host.name)
        dialog.content = L10n.string("Its window closes and this computer forgets it. When it can be reached now, it forgets this computer too; otherwise remove this computer in its Settings › Remote.")
        dialog.primaryButtonText = L10n.string("Remove")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            log.write("remote host removed: \(QAEventLog.masked(host.name))")
            onRemove?(host.id)
            await directory.forget(host.id)
        }
    }
}
