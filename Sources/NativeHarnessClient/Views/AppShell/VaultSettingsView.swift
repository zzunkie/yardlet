import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VaultSettingsView: View {
    @ObservedObject var vault: VaultCenter
    @State private var editing: Editing?
    @State private var confirmsEmptying = false
    @State private var passkeySites: [String] = []
    @State private var imported: Imported?
    @State private var backup: ShownBackup?
    @State private var backupToOpen: BackupFile?
    @State private var failure: String?
    @State private var codeSecrets: [UUID: OneTimeCodeSecret] = [:]
    @State private var linkSites: [UUID: String] = [:]
    @State private var linkFailure: String?
    @State private var query: String
    private let importsFromBrowsers: Bool
    @State private var browserImport: BrowserLoginImportRequest?
    @State private var browserImportNotice: String?

    init(vault: VaultCenter, query: String = "", importsFromBrowsers: Bool = MacBrowserHost.isAvailable) {
        self.vault = vault
        self.importsFromBrowsers = importsFromBrowsers
        _query = State(initialValue: query)
    }

    private struct Editing: Identifiable {
        let id = UUID()
        let item: VaultItem?
    }

    private struct Imported {
        let title: String
        let count: Int
        let files: [URL]
        var detail: String? = nil
    }

    private struct ShownBackup: Identifiable {
        let id = UUID()
        let export: VaultCenter.BackupExport
    }

    private struct BackupFile: Identifiable {
        let id = UUID()
        let url: URL
        let data: Data
    }

    private static let backupType = UTType(filenameExtension: VaultBackup.fileExtension, conformingTo: .data) ?? .data

    private var codeItems: [VaultItem] { vault.items.filter(\.hasOneTimeCode) }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var shownItems: [VaultItem] { vault.items.filter { $0.matches(query) } }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
            switchCard
            if !vault.items.isEmpty { searchField }
            if codeItems.contains(where: { $0.matches(query) }) { codeList }
            if vault.unlinkedCodes.contains(where: { $0.matches(query) }) { unlinkedList }
            VStack(alignment: .trailing, spacing: ParitySpace.s8) {
                itemList
                HStack(spacing: ParitySpace.s8) {
                    if importsFromBrowsers {
                        Button(L10n.string("Import from Another Browser…")) {
                            browserImport = BrowserLoginImportRequest(site: nil, scope: .newTasks)
                        }
                    }
                    Group {
                        Button(L10n.string("Import QR Code…"), action: { Task { await importQRCodes() } })
                        Button(L10n.string("Import File…"), action: { Task { await importFile() } })
                        if !vault.items.isEmpty {
                            Menu(L10n.string("Export")) {
                                Button(L10n.string("Encrypted Backup…"), action: exportBackup)
                                Button(L10n.string("CSV for Another Password Manager…"), action: exportCSV)
                            }
                            .fixedSize()
                        }
                        Button {
                            editing = Editing(item: nil)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .help(L10n.string("Add sign-in"))
                        .accessibilityLabel(L10n.string("Add sign-in"))
                    }
                    .disabled(!vault.isAllowedBuild)
                }
                .controlSize(.small)
                .settingsAnchor(SettingsSearch.Anchor.importLogins)
                .alert(imported?.title ?? "",
                       isPresented: Binding(get: { imported != nil }, set: { if !$0 { imported = nil } }),
                       presenting: imported) { result in
                    if result.count > 0, !result.files.isEmpty {
                        Button(L10n.string("Move the file to the Trash")) {
                            for file in result.files { try? FileManager.default.trashItem(at: file, resultingItemURL: nil) }
                        }
                        Button(L10n.string("Keep"), role: .cancel) {}
                    } else {
                        Button(L10n.string("OK"), role: .cancel) {}
                    }
                } message: { result in
                    if let detail = result.detail { Text(detail) }
                }
            }
            HStack(spacing: ParitySpace.s8) {
                if !vault.items.isEmpty {
                    Button(L10n.string("Delete all passwords…"), role: .destructive) { confirmsEmptying = true }
                        .controlSize(.small)
                }
                if let failure {
                    Text(failure)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .alert(L10n.string("Delete all saved passwords?"), isPresented: $confirmsEmptying) {
                Button(L10n.string("Delete All"), role: .destructive, action: { Task { await empty() } })
                Button(L10n.string("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.string("Every saved sign-in and its history is deleted from this Mac."))
            }
            if !isSearching { VaultWalletSection(vault: vault).padding(.top, ParitySpace.s8) }
        }
        .alert(L10n.string("Remove Yardlet's passkey on these sites too"),
               isPresented: Binding(get: { !passkeySites.isEmpty }, set: { if !$0 { passkeySites = [] } })) {
            Button(L10n.string("OK"), role: .cancel) {}
        } message: {
            Text(passkeySites.joined(separator: "\n"))
        }
        .sheet(item: $backup) { shown in
            VaultRecoveryKeySheet(export: shown.export) { backup = nil }
        }
        .sheet(item: $backupToOpen) { file in
            VaultBackupKeySheet(fileName: file.url.lastPathComponent, onImport: { key in
                await restore(file, key: key)
            }, onCancel: { backupToOpen = nil })
        }
        .sheet(item: $editing) { editing in
            VaultItemSheet(vault: vault, item: editing.item) { self.editing = nil }
        }
        .sheet(item: $browserImport, onDismiss: {
            guard let notice = browserImportNotice else { return }
            browserImportNotice = nil
            imported = Imported(title: notice, count: 0, files: [])
        }) { request in
            BrowserLoginImportSheet(request: request) { profile, sites, history in
                browserImportNotice = try await MacBrowserHost.shared.client.importFromBrowser(
                    profile, sites: sites, history: history, into: [nil])
            } onDone: {
                browserImport = nil
            }
        }
    }

    private var switchCard: some View {
        SettingsGroup {
            SettingsRow(title: YardletSetting.passwordManager.title, detail: YardletSetting.passwordManager.detail,
                        notes: vault.isAllowedBuild ? [] : [L10n.string("Available in team-signed builds of Yardlet.")],
                        anchor: YardletSetting.passwordManager.id) {
                Toggle(YardletSetting.passwordManager.title, isOn: Binding(
                    get: { vault.isAllowedBuild && vault.isEnabled }, set: { vault.isEnabled = $0 }))
                    .labelsHidden()
                    .toggleStyle(.paritySwitch)
                    .controlSize(.small)
                    .disabled(!vault.isAllowedBuild)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L10n.string("Search passwords"), text: $query)
                .textFieldStyle(.plain)
                .accessibilityLabel(L10n.string("Search passwords"))
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .parityCard(cornerRadius: ParityRadius.row)
    }

    private var codeList: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            Text(L10n.string("Two-factor codes"))
                .font(SettingsMetrics.groupTitleFont)
                .settingsAnchor(SettingsSearch.Anchor.twoFactorCodes)
            VStack(spacing: 0) {
                ForEach(Array(codeItems.filter { $0.matches(query) }.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider() }
                    HStack(spacing: ParitySpace.s12) {
                        VaultSettingsIcon(systemName: "number")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(SettingsMetrics.titleFont)
                                .lineLimit(1)
                            let detail = [item.identity, item.sites.joined(separator: ", ")].filter { !$0.isEmpty }
                                .joined(separator: " · ")
                            if !detail.isEmpty {
                                Text(detail)
                                    .font(SettingsMetrics.detailFont)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 8)
                        if let secret = codeSecrets[item.id] {
                            VaultLiveCode(vault: vault, secret: secret)
                        }
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .contain)
                }
            }
            .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
            .frame(maxWidth: .infinity)
            .parityCard()
        }
        .task(id: vault.isAllowedBuild ? codeItems.map(\.id) : []) {
            guard vault.isAllowedBuild else { return }
            var loaded: [UUID: OneTimeCodeSecret] = [:]
            for item in codeItems {
                loaded[item.id] = await vault.secret(of: item.id)?.oneTimeCode
                guard !Task.isCancelled else { return }
            }
            codeSecrets = loaded
        }
    }

    private var unlinkedList: some View {
        let all = vault.unlinkedCodes
        let codes = all.filter { $0.matches(query) }
        let ready = codes.filter { siteToLink($0) != nil }
        return VStack(alignment: .leading, spacing: ParitySpace.s8) {
            HStack(spacing: ParitySpace.s8) {
                Text(L10n.string("Two-factor codes with no site"))
                    .font(SettingsMetrics.groupTitleFont)
                Spacer(minLength: 8)
                Button(L10n.string("Link All")) { Task { await link(ready) } }
                    .controlSize(.small)
                    .disabled(ready.isEmpty || !vault.isAllowedBuild)
            }
            VStack(spacing: 0) {
                ForEach(Array(codes.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider() }
                    HStack(spacing: ParitySpace.s12) {
                        VaultSettingsIcon(systemName: "number")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(SettingsMetrics.titleFont)
                                .lineLimit(1)
                            if !item.username.isEmpty {
                                Text(item.username)
                                    .font(SettingsMetrics.detailFont)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 8)
                        TextField(L10n.string("Site"), text: Binding(get: { linkSites[item.id] ?? "" },
                                                                     set: { linkSites[item.id] = $0 }),
                                  prompt: Text(verbatim: "example.com"))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .frame(width: 180)
                            .onSubmit { Task { await link([item]) } }
                            .accessibilityLabel(L10n.format("Site for “%@”", item.name))
                        Button(L10n.string("Link")) { Task { await link([item]) } }
                            .disabled(siteToLink(item) == nil)
                    }
                    .controlSize(.small)
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .contain)
                }
            }
            .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
            .frame(maxWidth: .infinity)
            .parityCard()
            .disabled(!vault.isAllowedBuild)
            if let linkFailure {
                Text(linkFailure)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: all.map(\.id)) {
            let suggested = vault.suggestedSites(for: all.filter { linkSites[$0.id] == nil })
            for (id, site) in suggested { linkSites[id] = site }
        }
    }

    private func siteToLink(_ item: VaultItem) -> String? {
        VaultSite.normalize(linkSites[item.id] ?? "", suffixes: vault.suffixes)
    }

    private func link(_ codes: [VaultItem]) async {
        linkFailure = nil
        for item in codes {
            guard let site = siteToLink(item) else { continue }
            if await vault.link(item.id, to: site) == nil {
                linkFailure = L10n.string("Yardlet could not read this sign-in from the keychain.")
            } else {
                linkSites[item.id] = nil
            }
        }
    }

    private var itemList: some View {
        let shown = shownItems
        return VStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider() }
                VaultItemRow(item: item) { editing = Editing(item: item) }
            }
            if shown.isEmpty {
                Text(L10n.string(isSearching ? "No matching passwords" : "No saved passwords"))
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
        .frame(maxWidth: .infinity)
        .parityCard()
    }

    private func importFile() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, Self.backupType]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.string("Import")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let data = try? Data(contentsOf: url), VaultBackup.isBackup(data) {
            backupToOpen = BackupFile(url: url, data: data)
            return
        }
        var encoding = String.Encoding.utf8
        let text = (try? String(contentsOf: url, usedEncoding: &encoding)) ?? ""
        let count = await vault.importSignIns(VaultCSVImport.entries(text, suffixes: vault.suffixes))
        imported = Imported(title: L10n.format("Imported %lld sign-ins.", Int64(count)), count: count, files: [url])
    }

    private func exportCSV() {
        Task { @MainActor in
            failure = nil
            let export: VaultCenter.SignInExport
            do {
                guard let written = try await vault.exportSignIns(choosingFile: {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.commaSeparatedText]
                    panel.nameFieldStringValue = L10n.string("Yardlet Passwords.csv")
                    panel.message = L10n.string("Passkeys are not included. Anyone who can open the file can read the passwords in it.")
                    panel.prompt = L10n.string("Export")
                    return panel.runModal() == .OK ? panel.url : nil
                }) else { return }
                export = written
            } catch {
                failure = error.localizedDescription
                return
            }
            let title = export.unreadable > 0
                ? L10n.format("Exported %lld sign-ins. %lld could not be read and were left out.",
                              Int64(export.count), Int64(export.unreadable))
                : L10n.format("Exported %lld sign-ins.", Int64(export.count))
            imported = Imported(title: title, count: 0, files: [])
        }
    }

    private func exportBackup() {
        Task { @MainActor in
            failure = nil
            do {
                guard let export = try await vault.exportBackup(choosingFile: { offersWallet in
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [Self.backupType]
                    panel.nameFieldStringValue = L10n.string("Yardlet Passwords Backup") + "." + VaultBackup.fileExtension
                    panel.message = L10n.string("The backup is encrypted with a recovery key Yardlet shows next. Passkeys are not included.")
                    panel.prompt = L10n.string("Back Up")
                    let wallet = NSButton(checkboxWithTitle: L10n.string("Include addresses and cards"), target: nil, action: nil)
                    wallet.state = .on
                    if offersWallet { panel.accessoryView = wallet }
                    guard panel.runModal() == .OK, let url = panel.url else { return nil }
                    return (url, offersWallet && wallet.state == .on)
                }) else { return }
                backup = ShownBackup(export: export)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func restore(_ file: BackupFile, key: String) async -> String? {
        let contents: VaultBackup.Contents
        do {
            contents = try VaultBackup.open(file.data, recoveryKey: key)
        } catch {
            return error.localizedDescription
        }
        let restored = await vault.restoreBackup(contents)
        backupToOpen = nil
        var title = L10n.format("Imported %lld items from the backup.", Int64(restored.count))
        if restored.walletCount > 0 {
            title += " " + L10n.format("%lld addresses and cards were added.", Int64(restored.walletCount))
        }
        let detail = restored.passkeys.isEmpty ? nil
            : L10n.string("Passkeys stay on the Mac that made them. Make a new Yardlet passkey on each of these sites:")
                + "\n" + restored.passkeys.joined(separator: "\n")
        Task { @MainActor in imported = Imported(title: title, count: restored.count, files: [], detail: detail) }
        return nil
    }

    private func importQRCodes() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.string("Import")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let found = VaultQRCodeReader.setups(in: panel.urls.flatMap(VaultQRCodeReader.messages(in:)))
        let count = await vault.importOneTimeCodes(found.setups)
        var title = found.setups.isEmpty && found.unsupported == 0
            ? L10n.string("No two-factor QR code is in the picture.")
            : L10n.format("Imported %lld two-factor codes.", Int64(count))
        if found.unsupported > 0 {
            title = L10n.format("Imported %lld two-factor codes. %lld counter-based codes were left out.",
                                Int64(count), Int64(found.unsupported))
        }
        imported = Imported(title: title, count: count, files: panel.urls)
    }

    private func empty() async {
        do {
            failure = nil
            let sites = try await vault.clear()
            guard !sites.isEmpty else { return }
            Task { @MainActor in passkeySites = sites }
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct VaultItemRow: View {
    let item: VaultItem
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: ParitySpace.s12) {
                VaultSettingsIcon(systemName: "key.horizontal")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: ParitySpace.s8) {
                        Text(item.name)
                            .font(SettingsMetrics.titleFont)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !item.identity.isEmpty {
                            Text(item.identity)
                                .font(SettingsMetrics.detailFont)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                    }
                    Text(detail)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(item.policy.title)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 104, alignment: .leading)
                Text(lastUsed)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 72, alignment: .trailing)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, ParitySpace.s12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.name)
        .accessibilityValue(([item.identity, detail, item.policy.title, lastUsed]).filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private var detail: String {
        [item.sites.joined(separator: ", "), item.kindsTitle].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var lastUsed: String {
        item.lastUsedAt.map { $0.formatted(.relative(presentation: .named)) } ?? "—"
    }
}

struct VaultSettingsIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(width: 20)
            .accessibilityHidden(true)
    }
}
