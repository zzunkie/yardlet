import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class SettingsPane {
    let view = ScrollViewer()
    private let remote: RemoteSettingsPane?
    private let connect: ConnectToMacSection

    private let model: AppModel
    private let duplicateSection = StackPanel()
    var onTrayPreferenceChange: () -> Void = {}
    private let trayToggle = SettingsGroup.toggle(named: L10n.string("Show in notification area"))

    init(model: AppModel, directory: RemoteHostDirectory, log: QAEventLog) {
        self.model = model
        let service = model.remoteControl
        remote = service.map { RemoteSettingsPane(service: $0) }
        connect = ConnectToMacSection(directory: directory, log: log)
        let page = StackPanel()
        page.padding = Thickness(left: 36, top: 24, right: 36, bottom: 36)
        page.maxWidth = 1000
        let title = TextBlock()
        title.text = L10n.string("Settings")
        title.fontSize = 28
        title.fontWeight = UWP.FontWeight(weight: 600)
        title.foreground = WindowsTheme.text.brush
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 8)
        page.children.append(title)
        page.children.append(SettingsGroup.groupTitle(L10n.string("General")))
        page.children.append(SettingsGroup([trayRow()]).view)
        page.children.append(duplicateSection)
        showDuplicateAccounts()
        if let remote {
            page.children.append(SettingsGroup.groupTitle(L10n.string("Remote")))
            page.children.append(remote.view)
        }
        page.children.append(SettingsGroup.groupTitle(L10n.string("Connect to a Mac")))
        page.children.append(connect.view)
        view.content = page
        view.verticalScrollBarVisibility = .auto
    }

    var onOpenHost: (String) -> Void {
        get { connect.onOpen }
        set { connect.onOpen = newValue }
    }

    var onRemoveHost: (String) -> Void {
        get { connect.onRemove }
        set { connect.onRemove = newValue }
    }

    func revealConnect() {
        try? view.updateLayout()
        connect.focusLink()
    }

    func show() {
        let isShown = MenuBarPreference.isShown()
        if trayToggle.isOn != isShown { trayToggle.isOn = isShown }
        remote?.show()
        Task {
            for harness in Set(model.connections.connections.map(\.harness)) {
                await model.connections.inspectRegistrations(for: harness, runtimeSelections: model.runtimeSelections)
            }
        }
    }

    private func trayRow() -> UIElement {
        trayToggle.isOn = MenuBarPreference.isShown()
        trayToggle.toggled.addHandler { [weak self] _, _ in
            guard let self, self.trayToggle.isOn != MenuBarPreference.isShown() else { return }
            UserDefaults.yardlet.set(self.trayToggle.isOn, forKey: MenuBarPreference.key)
            self.onTrayPreferenceChange()
        }
        return SettingsGroup.row(title: L10n.string("Show in notification area"), description: L10n.string(
            "Lists running, unread and recent tasks and your usage. Closing the window keeps Yardlet and its tasks running there."),
                                 control: trayToggle).row
    }

    private func showDuplicateAccounts() {
        let duplicates = withObservationTracking {
            model.connections.connections.filter { model.connections.duplicateOwners[$0.id] != nil }
        } onChange: { [weak self] in
            Task { @MainActor in self?.showDuplicateAccounts() }
        }
        duplicateSection.children.clear()
        guard !duplicates.isEmpty else { return }
        duplicateSection.children.append(SettingsGroup.groupTitle(L10n.string("Harness Accounts")))
        let group = SettingsGroup()
        for connection in duplicates {
            let title = model.connections.displayName(of: connection) + " · " + L10n.string("Duplicate sign-in")
            let remove = SettingsGroup.button(L10n.string("Remove from List")) { [weak self] in self?.removeDuplicate(connection) }
            group.append(SettingsGroup.row(title: title, description: AccountChoice.duplicateGuidance, control: remove).row)
        }
        duplicateSection.children.append(group.view)
    }

    private func removeDuplicate(_ connection: ProviderConnection) {
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", model.connections.displayName(of: connection))
        dialog.content = AccountChoice.duplicateGuidance
        dialog.primaryButtonText = L10n.string("Remove from List")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.xamlRoot = view.xamlRoot
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary,
                  model.connections.duplicateOwners[connection.id] != nil else { return }
            do { try await model.connections.remove(connection, runtimeSelections: model.runtimeSelections) }
            catch { duplicateSection.children.append(SettingsGroup.text(error.localizedDescription)) }
        }
    }
}

@MainActor
final class SettingsGroup {
    let view = Border()
    private let rows = StackPanel()

    init(_ contents: [UIElement] = []) {
        view.background = WindowsTheme.elevated.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        view.padding = Thickness(left: 16, top: 0, right: 16, bottom: 0)
        view.child = rows
        for content in contents { append(content) }
    }

    @discardableResult
    func append(_ content: UIElement) -> Border {
        let row = Border()
        row.padding = Thickness(left: 0, top: 12, right: 0, bottom: 12)
        if rows.children.size > 0 {
            row.borderBrush = WindowsTheme.separator.brush
            row.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        }
        row.child = content
        rows.children.append(row)
        return row
    }

    static func groupTitle(_ words: String) -> TextBlock {
        let block = TextBlock()
        block.text = words
        block.fontSize = 13
        block.fontWeight = UWP.FontWeight(weight: 600)
        block.foreground = WindowsTheme.text.brush
        block.margin = Thickness(left: 0, top: 20, right: 0, bottom: 8)
        return block
    }

    static func row(title: String, description: String? = nil, control: FrameworkElement? = nil)
        -> (row: Grid, description: TextBlock) {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.verticalAlignment = .center
        words.spacing = 2
        words.children.append(text(title, isTitle: true))
        let detail = text(description ?? "")
        detail.visibility = (description ?? "").isEmpty ? .collapsed : .visible
        words.children.append(detail)
        row.children.append(words)
        if let control {
            control.verticalAlignment = .center
            try? Grid.setColumn(control, 1)
            row.children.append(control)
        }
        return (row, detail)
    }

    static func text(_ value: String, isTitle: Bool = false) -> TextBlock {
        let block = TextBlock()
        block.text = value
        block.fontSize = isTitle ? 13 : 12
        block.foreground = isTitle ? WindowsTheme.text.brush : WindowsTheme.secondaryText.brush
        if isTitle { block.fontWeight = UWP.FontWeight(weight: 500) }
        block.textWrapping = .wrap
        return block
    }

    static func toggle(named name: String) -> ToggleSwitch {
        let toggle = ToggleSwitch()
        toggle.onContent = ""
        toggle.offContent = ""
        toggle.minWidth = 0
        try? AutomationProperties.setName(toggle, name)
        return toggle
    }

    static func button(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = title
        button.click.addHandler { _, _ in action() }
        return button
    }
}

@MainActor
final class ConnectToMacSection {
    let view = StackPanel()
    var onOpen: (String) -> Void = { _ in }
    var onRemove: (String) -> Void = { _ in }

    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let linkField = TextBox()
    private let connectButton = Button()
    private let connectStatus = SettingsGroup.text("")
    private let pairedMacs: PairedMacsList

    init(directory: RemoteHostDirectory, log: QAEventLog) {
        self.directory = directory
        self.log = log
        pairedMacs = PairedMacsList(directory: directory, log: log)

        let content = StackPanel()
        content.spacing = 12
        content.children.append(SettingsGroup.text(L10n.string("Follow and drive another Mac's tasks here. On that Mac, open Settings › Remote, choose Pair…, then Copy link, and paste the link below.")))
        let entry = Grid()
        entry.columnSpacing = 8
        SidebarStyle.columns(entry, [SidebarStyle.star, SidebarStyle.auto])
        linkField.placeholderText = "yardlet-remote://pair?…"
        try? AutomationProperties.setName(linkField, L10n.string("Connection link"))
        entry.children.append(linkField)
        connectButton.content = L10n.string("Connect")
        try? AutomationProperties.setName(connectButton, L10n.string("Connect"))
        connectButton.click.addHandler { [weak self] _, _ in self?.connect() }
        try? Grid.setColumn(connectButton, 1)
        entry.children.append(connectButton)
        content.children.append(entry)
        connectStatus.visibility = .collapsed
        content.children.append(connectStatus)
        content.children.append(SettingsGroup.text(L10n.string("The link works once, for 5 minutes. Pair once while both computers are together; from then on this computer connects on the same network, over Tailscale or through the Yardlet server.")))
        view.children.append(SettingsGroup([content]).view)

        pairedMacs.onOpen = { [weak self] hostID in self?.onOpen(hostID) }
        pairedMacs.onRemove = { [weak self] hostID in self?.onRemove(hostID) }
        view.children.append(pairedMacs.view)
        followHosts()
    }

    func focusLink() {
        _ = try? linkField.focus(.programmatic)
    }

    private func followHosts() {
        let hosts = withObservationTracking {
            directory.hosts
        } onChange: { [weak self] in
            Task { @MainActor in self?.followHosts() }
        }
        pairedMacs.show(hosts)
    }

    private func showStatus(_ words: String) {
        connectStatus.text = words
        connectStatus.visibility = words.isEmpty ? .collapsed : .visible
    }

    private func connect() {
        let link = linkField.text
        guard !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        connectButton.isEnabled = false
        showStatus(L10n.string("Connecting…"))
        log.write("remote pairing")
        Task {
            defer { connectButton.isEnabled = true }
            do {
                let host = try await directory.pair(link: link)
                log.write("remote paired: \(host.name)")
                linkField.text = ""
                showStatus("")
                onOpen(host.id)
            } catch let failure as RemoteHostDirectory.PairingFailure {
                log.write("remote pairing failed: \(failure.message)")
                showStatus(failure.message)
            } catch {
                showStatus(error.localizedDescription)
            }
        }
    }
}
