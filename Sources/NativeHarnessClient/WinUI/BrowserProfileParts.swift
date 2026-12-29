import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum BrowserProfileParts {
    static func glyph(of choice: BrowserTaskProfiles.Choice) -> String {
        switch choice {
        case .shared: "\u{E716}"
        case .temporary: "\u{E727}"
        case .named: "\u{E77B}"
        }
    }

    static func items(_ profiles: BrowserTaskProfiles, session: UUID,
                      choose: @escaping @MainActor (BrowserTaskProfiles.Choice) -> Void,
                      create: @escaping @MainActor () -> Void) -> [MenuFlyoutItemBase] {
        let current = profiles.choice(for: session)
        let choices: [(BrowserTaskProfiles.Choice, String)] = [(.shared, L10n.string("Shared"))]
            + profiles.namedProfiles.map { (.named($0.id), $0.name) } + [(.temporary, L10n.string("Temporary (Private)"))]
        let items = choices.map { choice, title -> MenuFlyoutItemBase in
            let item = RadioMenuFlyoutItem()
            item.text = title
            item.groupName = "browser profile"
            item.isChecked = choice == current
            item.click.addHandler { _, _ in choose(choice) }
            return item
        }
        return items + [MenuFlyoutSeparator(), TaskActions.item(L10n.string("New Profile…"), action: create)]
    }

    static func askName(_ title: String, action: String, name: String = "", explains: Bool = false, over root: XamlRoot?,
                        save: @escaping @MainActor (String) -> Void) {
        let field = TextBox()
        field.text = name
        field.placeholderText = L10n.string("Name")
        try? AutomationProperties.setName(field, L10n.string("Name"))
        let content = StackPanel()
        content.spacing = 12
        content.minWidth = 320
        content.children.append(field)
        if explains {
            content.children.append(SettingsGroup.text(L10n.string(
                "A new profile starts with no sign-ins. Import them from another browser, or sign in on its tabs.")))
        }
        let dialog = ContentDialog()
        dialog.title = title
        dialog.content = content
        dialog.primaryButtonText = action
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.isPrimaryButtonEnabled = !BrowserTaskProfiles.cleanName(name).isEmpty
        dialog.place(over: root)
        let typing = field.textChanged.addHandler { sender, _ in
            guard let field = sender as? TextBox else { return }
            dialog.isPrimaryButtonEnabled = !BrowserTaskProfiles.cleanName(field.text).isEmpty
        }
        field.loaded.addHandler { sender, _ in
            guard let field = sender as? TextBox else { return }
            try? field.selectAll()
            _ = try? field.focus(.programmatic)
        }
        Task {
            let result = await DialogLeaving.answer(of: dialog) { field.text != name }
            typing.dispose()
            guard result == .primary else { return }
            let name = BrowserTaskProfiles.cleanName(field.text)
            if !name.isEmpty { save(name) }
        }
    }
}

@MainActor
final class BrowserProfileSettings {
    let view = StackPanel()
    private(set) var places: [String: FrameworkElement] = [:]
    private let browser: AppBrowser
    private let log: QAEventLog
    private let list = Border()
    private var reads = 0

    init(browser: AppBrowser, log: QAEventLog) {
        self.browser = browser
        self.log = log
        view.children.append(SettingsGroup.groupTitle(L10n.string("Browser profiles")))
        view.children.append(list)
        follow()
    }

    private func follow() {
        reads += 1
        let read = reads
        withObservationTracking {
            draw()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.follow()
            }
        }
    }

    private func draw() {
        let profiles = browser.profiles, group = SettingsGroup()
        let create = SettingsGroup.button(L10n.string("New Profile…")) { [weak self] in self?.create() }
        places[SettingsSearch.Anchor.browserProfiles] = group.append(SettingsGroup.row(
            title: L10n.string("Shared"),
            description: L10n.string("Tasks use this profile unless you choose another one from the browser panel's menu."),
            control: create).row)
        for profile in profiles.namedProfiles {
            let more = ComposerParts.iconButton("\u{E712}", name: L10n.format("More for %@", profile.name), size: 14,
                                                foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
            more.width = 32
            more.height = 32
            more.flyout = menu(profile)
            group.append(SettingsGroup.row(title: profile.name, description: profiles.usage(of: profile), control: more).row)
        }
        list.child = group.view
    }

    private func menu(_ profile: BrowserTaskProfiles.NamedProfile) -> MenuFlyout {
        let menu = MenuFlyout(), id = profile.id
        menu.items.append(TaskActions.item(L10n.string("Rename…")) { [weak self] in
            guard let self, let profile = self.browser.profiles.namedProfile(id) else { return }
            BrowserProfileParts.askName(L10n.string("Rename Browser Profile"), action: L10n.string("Rename"), name: profile.name,
                                        over: self.view.xamlRoot) { [weak self] in
                self?.browser.profiles.renameNamedProfile(id, to: $0)
            }
        })
        menu.items.append(TaskActions.item(L10n.string("Import from Another Browser…")) { [weak self] in
            guard let self, let profile = self.browser.profiles.namedProfile(id) else { return }
            BrowserLoginImportDialog.open(BrowserLoginImportRequest(site: nil, scope: .named(profile.name)),
                                          into: [BrowserTabProfile(key: id.uuidString, kind: .named)], client: self.browser.client,
                                          over: self.view) { [weak self] notice, _ in
                guard let self else { return }
                AgentParts.tell(L10n.string("Import from Another Browser"), notice, over: self.view)
            }
        })
        menu.items.append(MenuFlyoutSeparator())
        menu.items.append(TaskActions.item(L10n.string("Delete…")) { [weak self] in self?.delete(id) })
        return menu
    }

    private func create() {
        BrowserProfileParts.askName(L10n.string("New Browser Profile"), action: L10n.string("Create"), explains: true,
                                    over: view.xamlRoot) { [weak self] in
            self?.browser.profiles.addNamedProfile(name: $0)
            self?.log.write("browser profile made")
        }
    }

    private func delete(_ id: UUID) {
        guard let profile = browser.profiles.namedProfile(id) else { return }
        let dialog = ContentDialog()
        dialog.title = L10n.format("Delete the profile “%@”?", profile.name)
        dialog.content = ConversationStyle.prose(L10n.string(
            "Its sign-ins and site data are deleted from this PC. Tasks that use it move to Shared."))
        dialog.primaryButtonText = L10n.string("Delete")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        Task { [weak self] in
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            self?.browser.removeNamedProfile(id)
            self?.log.write("browser profile deleted")
        }
    }
}
