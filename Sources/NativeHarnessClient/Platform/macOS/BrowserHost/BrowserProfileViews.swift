import SwiftUI

extension BrowserTaskProfiles.Choice {
    @MainActor
    func title(in profiles: BrowserTaskProfiles) -> String {
        switch self {
        case .shared: L10n.string("Shared")
        case .isolated: L10n.string("Isolated")
        case .temporary: L10n.string("Private")
        case .named(let id): profiles.namedProfile(id)?.name ?? L10n.string("Shared")
        }
    }

    var systemName: String {
        switch self {
        case .shared: "person.2"
        case .isolated: "lock"
        case .temporary: "hand.raised"
        case .named: "person.crop.circle"
        }
    }

    @MainActor
    func help(in profiles: BrowserTaskProfiles) -> String {
        switch self {
        case .shared:
            L10n.string("This task uses the shared browser profile, with your sign-ins.")
        case .isolated:
            L10n.string("This task has its own copy of the shared profile's cookies. Sites that keep sign-ins in local storage start signed out.")
        case .temporary:
            L10n.string("This task starts with no cookies or site data, and they are gone once its tabs close.")
        case .named(let id):
            L10n.format("This task uses the browser profile “%@”.", profiles.namedProfile(id)?.name ?? "")
        }
    }
}

struct BrowserProfileMenuContent: View {
    let profiles: BrowserTaskProfiles
    let session: UUID
    let choose: @MainActor @Sendable (BrowserTaskProfiles.Choice) -> Void
    let newProfile: () -> Void

    var body: some View {
        let current = profiles.choice(for: session)
        Picker(L10n.string("Profile"), selection: Binding(get: { current }, set: choose)) {
            Text(L10n.string("Shared")).tag(BrowserTaskProfiles.Choice.shared)
            ForEach(profiles.namedProfiles) { profile in
                Text(profile.name).tag(BrowserTaskProfiles.Choice.named(profile.id))
            }
            if profiles.storage == .perTask || current == .isolated {
                Text(L10n.string("Isolated from Shared")).tag(BrowserTaskProfiles.Choice.isolated)
            }
            Text(L10n.string("Temporary (Private)")).tag(BrowserTaskProfiles.Choice.temporary)
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Button(L10n.string("New Profile…"), action: newProfile)
    }
}

struct BrowserProfilePill: View {
    let profiles: BrowserTaskProfiles
    let session: UUID
    let choose: @MainActor @Sendable (BrowserTaskProfiles.Choice) -> Void
    let newProfile: () -> Void

    static func isShown(_ profiles: BrowserTaskProfiles, session: UUID) -> Bool {
        profiles.choice(for: session) != .shared || !profiles.namedProfiles.isEmpty
    }

    var body: some View {
        let current = profiles.choice(for: session)
        Menu {
            BrowserProfileMenuContent(profiles: profiles, session: session, choose: choose, newProfile: newProfile)
        } label: {
            ParityComposerControl(title: current.title(in: profiles), systemName: current.systemName, showsChevron: true)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .help(current.help(in: profiles))
        .accessibilityLabel(L10n.format("Browser profile: %@", current.title(in: profiles)))
    }
}

struct BrowserProfileNameSheet: View {
    let title: String
    let action: String
    var showsPasskeys = false
    let onSave: (String, Bool) -> Void
    let onCancel: () -> Void
    @State private var name: String
    @State private var passkeys = true
    @FocusState private var isNameFocused: Bool

    init(title: String, action: String, name: String = "", showsPasskeys: Bool = false,
         onSave: @escaping (String, Bool) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.action = action
        self.showsPasskeys = showsPasskeys
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: name)
    }

    private var cleaned: String { BrowserTaskProfiles.cleanName(name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField(L10n.string("Name"), text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isNameFocused)
                .onSubmit { if !cleaned.isEmpty { onSave(cleaned, passkeys) } }
            if showsPasskeys {
                Toggle(L10n.string("Use your Touch ID passkeys"), isOn: $passkeys)
                Text(L10n.string("A new profile starts with no sign-ins. Import them from another browser, or sign in on its tabs."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L10n.string("Cancel"), role: .cancel, action: onCancel)
                    .keyboardShortcut(MacShortcut.dismiss.binding)
                Button(action) { onSave(cleaned, passkeys) }
                    .keyboardShortcut(MacShortcut.confirmDialog.binding)
                    .disabled(cleaned.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { isNameFocused = true }
    }
}

struct BrowserProfilesSettingsView: View {
    let profiles: BrowserTaskProfiles
    var importLogins: (BrowserTaskProfiles.NamedProfile) -> Void
    var onCreate: (String, Bool) -> Void
    var onRename: (UUID, String) -> Void
    var onDelete: (UUID) -> Void
    @State private var creating = false
    @State private var renaming: BrowserTaskProfiles.NamedProfile?
    @State private var deleting: BrowserTaskProfiles.NamedProfile?

    var body: some View {
        SettingsGroup(title: L10n.string("Browser profiles")) {
            SettingsRow(title: L10n.string("Shared"),
                        detail: L10n.string("Tasks use this profile unless you choose another one from the browser panel's menu."),
                        anchor: SettingsSearch.Anchor.browserProfiles) {
                Button(L10n.string("New Profile…")) { creating = true }
                    .controlSize(.small)
            }
            ForEach(profiles.namedProfiles) { profile in
                Divider()
                SettingsRow(title: profile.name, detail: usage(of: profile)) {
                    Menu {
                        Button(L10n.string("Rename…")) { renaming = profile }
                        Button(L10n.string("Import from Another Browser…")) { importLogins(profile) }
                        Divider()
                        Button(L10n.string("Delete…"), role: .destructive) { deleting = profile }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(L10n.format("More for %@", profile.name))
                }
            }
        }
        .sheet(isPresented: $creating) {
            BrowserProfileNameSheet(title: L10n.string("New Browser Profile"), action: L10n.string("Create"), showsPasskeys: true,
                                    onSave: { name, passkeys in
                                        onCreate(name, passkeys)
                                        creating = false
                                    }, onCancel: { creating = false })
        }
        .sheet(item: $renaming) { profile in
            BrowserProfileNameSheet(title: L10n.string("Rename Browser Profile"), action: L10n.string("Rename"), name: profile.name,
                                    onSave: { name, _ in
                                        onRename(profile.id, name)
                                        renaming = nil
                                    }, onCancel: { renaming = nil })
        }
        .alert(L10n.format("Delete the profile “%@”?", deleting?.name ?? ""),
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { profile in
            Button(L10n.string("Delete"), role: .destructive) { onDelete(profile.id) }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.string("Its sign-ins and site data are deleted from this Mac. Tasks that use it move to Shared."))
        }
    }

    private func usage(of profile: BrowserTaskProfiles.NamedProfile) -> String? {
        let count = profiles.sessions(using: profile.id).count
        return switch count {
        case 0: nil
        case 1: L10n.string("Used by 1 task")
        default: L10n.format("Used by %lld tasks", Int64(count))
        }
    }
}

struct BrowserProfilesSettings: View {
    @State private var importing: BrowserTaskProfiles.NamedProfile?
    @State private var notice: String?
    @State private var pendingNotice: String?

    var body: some View {
        let host = MacBrowserHost.shared
        BrowserProfilesSettingsView(
            profiles: host.profiles,
            importLogins: { importing = $0 },
            onCreate: { name, passkeys in host.profiles.addNamedProfile(name: name, passkeys: passkeys) },
            onRename: { host.profiles.renameNamedProfile($0, to: $1) },
            onDelete: { host.removeNamedProfile($0) })
        .sheet(item: $importing, onDismiss: {
            notice = pendingNotice
            pendingNotice = nil
        }) { profile in
            BrowserLoginImportSheet(request: BrowserLoginImportRequest(site: nil, scope: .named(profile.name))) { browser, sites, history in
                let target = BrowserTabProfile(key: profile.id.uuidString, kind: .named, passkeys: profile.passkeys ? nil : false)
                pendingNotice = try await host.client.importFromBrowser(browser, sites: sites, history: history, into: [target])
            } onDone: {
                importing = nil
            }
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button(L10n.string("OK"), role: .cancel) {}
        }
    }
}

extension BrowserHostPaneController {
    var taskProfiles: BrowserTaskProfiles? {
        guard !BrowserTaskProfiles.isTaskless(session), client.profileSummary != nil else { return nil }
        return MacBrowserHost.shared.profiles
    }

    func chooseProfile(_ choice: BrowserTaskProfiles.Choice) {
        MacBrowserHost.shared.chooseProfile(choice, for: session)
    }

    func createProfile(name: String, passkeys: Bool) {
        guard let profile = MacBrowserHost.shared.profiles.addNamedProfile(name: name, passkeys: passkeys) else { return }
        chooseProfile(.named(profile.id))
    }
}
