import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConnectorAddDialog {
    private let center: ConnectorCenter
    private let log = QAEventLog.shared
    private let dialog = ContentDialog()
    private let search = TextBox()
    private let list = StackPanel()
    private var expanded: String?
    private var busy: String?
    private var failure: (row: String, message: String)?
    private var typed: [String: String] = [:]
    private var onClose: () -> Void = {}

    private static let customID = "custom"

    init(center: ConnectorCenter, query: String = "") {
        self.center = center
        search.text = query
    }

    func show(in owner: FrameworkElement, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let content = StackPanel()
        content.spacing = 10
        content.width = 480
        content.children.append(SettingsGroup.text(
            L10n.string("Pick a service. Sign-ins and keys stay on this computer, sealed for your Windows account.")))
        search.placeholderText = L10n.string("Search services")
        try? AutomationProperties.setName(search, L10n.string("Search services"))
        search.textChanged.addHandler { [weak self] _, _ in self?.draw() }
        content.children.append(search)
        let scroller = ScrollViewer()
        scroller.content = list
        scroller.maxHeight = 460
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        content.children.append(scroller)
        list.spacing = 4
        dialog.title = L10n.string("Add connector")
        dialog.content = content
        dialog.closeButtonText = L10n.string("Done")
        dialog.xamlRoot = owner.xamlRoot
        dialog.requestedTheme = owner.actualTheme
        draw()
        log.write("connector add: shown")
        Task {
            _ = try? await dialog.showAsync()?.get()
            self.onClose()
        }
    }

    private var query: String { search.text.trimmingCharacters(in: .whitespaces) }

    private func draw() {
        list.children.clear()
        let gitHubSignIn = center.canSignInToGitHub
        let oneClick = ConnectorSetupGuide.Kind.oneClick.presets(gitHubSignIn: gitHubSignIn)
            .filter { Self.offered($0, in: center) && ConnectorSetupGuide.matches($0, query: query) }
        let keys = ConnectorSetupGuide.Kind.key.presets(gitHubSignIn: gitHubSignIn)
            .filter { ![.appStoreConnectKey, .mailPassword].contains($0.signIn) && ConnectorSetupGuide.matches($0, query: query) }
        if !oneClick.isEmpty {
            list.children.append(heading(L10n.string("Connect in one click")))
            for preset in oneClick { list.children.append(presetRow(preset, kind: .oneClick)) }
        }
        if !keys.isEmpty {
            list.children.append(heading(L10n.string("Paste a key or token")))
            for preset in keys { list.children.append(presetRow(preset, kind: .key)) }
        }
        if oneClick.isEmpty, keys.isEmpty {
            list.children.append(SettingsGroup.text(L10n.string("No service in the directory has that name. Add it by its address below.")))
        }
        list.children.append(heading(L10n.string("Another MCP server")))
        list.children.append(customRow())
    }

    static func offered(_ preset: ConnectorPreset, in center: ConnectorCenter) -> Bool {
        preset.signIn != .macPermission && center.isAvailable(preset)
    }

    private func heading(_ words: String) -> TextBlock {
        let block = SettingsGroup.groupTitle(words)
        block.margin = Thickness(left: 0, top: 12, right: 0, bottom: 2)
        return block
    }

    private func presetRow(_ preset: ConnectorPreset, kind: ConnectorSetupGuide.Kind) -> UIElement {
        let panel = StackPanel()
        panel.spacing = 6
        panel.padding = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        let isAdded = ConnectorSettingsProjection.isAdded(preset, in: center)
        let isOpen = expanded == preset.id
        let control: FrameworkElement
        if busy == preset.id {
            let ring = ProgressRing()
            ring.width = 16
            ring.height = 16
            ring.isActive = true
            control = ring
        } else if isAdded {
            let button = SettingsGroup.button(L10n.string("Added")) {}
            button.isEnabled = false
            control = button
        } else if kind == .oneClick {
            control = SettingsGroup.button(L10n.string("Connect")) { [weak self] in
                self?.add(row: preset.id, name: preset.name, serverURL: preset.serverURL, preset: preset)
            }
        } else {
            control = SettingsGroup.button(isOpen ? L10n.string("Cancel") : L10n.string("Connect")) { [weak self] in
                self?.toggle(preset.id)
            }
        }
        try? AutomationProperties.setName(control, "\(preset.name)")
        panel.children.append(SettingsGroup.row(title: preset.name,
                                                description: ConnectorSettingsProjection.addSummary(preset, in: center),
                                                control: control).row)
        if isOpen, kind == .key, !isAdded {
            let key = "\(preset.id).token"
            let entry = StackPanel()
            entry.orientation = .horizontal
            entry.spacing = 6
            let field = PasswordBox()
            field.placeholderText = preset.tokenQueryParameter == nil ? L10n.string("Access token") : L10n.string("API key")
            try? AutomationProperties.setName(field, field.placeholderText)
            field.width = 280
            field.passwordChanged.addHandler { [weak self] sender, _ in
                guard let field = sender as? PasswordBox else { return }
                self?.typed[key] = field.password
            }
            entry.children.append(field)
            entry.children.append(SettingsGroup.button(L10n.string("Add and connect")) { [weak self] in
                guard let self, let token = ConnectorSettings.trimmed(self.typed[key]) else { return }
                self.add(row: preset.id, name: preset.name, serverURL: preset.serverURL, token: token, preset: preset)
            })
            panel.children.append(entry)
            if let guide = ConnectorSetupGuide.guide(for: preset) {
                for link in guide.links {
                    let button = HyperlinkButton()
                    button.content = link.title
                    button.click.addHandler { _, _ in WindowsBrowser.openLink(link.url) }
                    panel.children.append(button)
                }
            }
        }
        if let failure, failure.row == preset.id { panel.children.append(error(failure.message)) }
        return panel
    }

    private func customRow() -> UIElement {
        let panel = StackPanel()
        panel.spacing = 6
        panel.padding = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        let isOpen = expanded == Self.customID
        let toggle = SettingsGroup.button(isOpen ? L10n.string("Cancel") : L10n.string("Add…")) { [weak self] in
            self?.toggle(Self.customID)
        }
        panel.children.append(SettingsGroup.row(title: L10n.string("Add by URL"),
                                                description: L10n.string("A remote MCP server (Streamable HTTP)"),
                                                control: toggle).row)
        guard isOpen else { return panel }
        panel.children.append(field(L10n.string("Name"), key: "name"))
        panel.children.append(field(L10n.string("MCP server URL"), key: "url", placeholder: "https://"))
        let note = SettingsGroup.text(L10n.string("Only for a server without a sign-in Yardlet can use: an access token, or an OAuth client you registered with it."))
        let details = Expander()
        details.header = L10n.string("Sign-in details (optional)")
        details.horizontalAlignment = .stretch
        details.horizontalContentAlignment = .stretch
        let inner = StackPanel()
        inner.spacing = 6
        inner.children.append(note)
        inner.children.append(secret(L10n.string("Access token"), key: "token"))
        inner.children.append(field(L10n.string("OAuth client ID"), key: "client"))
        inner.children.append(secret(L10n.string("Client secret (optional)"), key: "secret"))
        inner.children.append(ConnectorSettings.redirectLine())
        details.content = inner
        panel.children.append(details)
        let add = SettingsGroup.button(L10n.string("Add and connect")) { [weak self] in self?.addCustom() }
        add.horizontalAlignment = .right
        panel.children.append(add)
        if let failure, failure.row == Self.customID { panel.children.append(error(failure.message)) }
        return panel
    }

    private func field(_ title: String, key: String, placeholder: String? = nil) -> TextBox {
        let field = TextBox()
        field.header = title
        field.placeholderText = placeholder ?? ""
        field.text = typed[key] ?? ""
        try? AutomationProperties.setName(field, title)
        field.textChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? TextBox else { return }
            self?.typed[key] = field.text
        }
        return field
    }

    private func secret(_ title: String, key: String) -> PasswordBox {
        let field = PasswordBox()
        field.header = title
        field.password = typed[key] ?? ""
        try? AutomationProperties.setName(field, title)
        field.passwordChanged.addHandler { [weak self] sender, _ in
            guard let field = sender as? PasswordBox else { return }
            self?.typed[key] = field.password
        }
        return field
    }

    private func error(_ message: String) -> TextBlock {
        let block = SettingsGroup.text(message)
        block.foreground = SidebarStyle.red.brush
        block.isTextSelectionEnabled = true
        return block
    }

    private func toggle(_ row: String) {
        expanded = expanded == row ? nil : row
        typed = [:]
        if failure?.row != row { failure = nil }
        draw()
    }

    private func addCustom() {
        guard let url = ConnectorSettingsProjection.serverURL(from: typed["url"] ?? "") else {
            failure = (Self.customID, L10n.string("Enter a full URL, such as https://example.com"))
            draw()
            return
        }
        let client = ConnectorSettings.trimmed(typed["client"]).map { (id: $0, secret: Optional(typed["secret"] ?? "")) }
        add(row: Self.customID, name: typed["name"] ?? "", serverURL: url, token: ConnectorSettings.trimmed(typed["token"]),
            client: client, preset: nil)
    }

    private func add(row: String, name: String, serverURL: URL, token: String? = nil,
                     client: (id: String, secret: String?)? = nil, preset: ConnectorPreset?) {
        busy = row
        failure = nil
        draw()
        log.write("connector add: \(preset?.id ?? "custom")")
        Task {
            do {
                let record = try await center.add(name: name, serverURL: serverURL, token: token, client: client,
                                                  preset: preset)
                center.connect(record.id)
                busy = nil
                try? dialog.hide()
            } catch {
                busy = nil
                failure = (row, error.localizedDescription)
                draw()
            }
        }
    }
}
