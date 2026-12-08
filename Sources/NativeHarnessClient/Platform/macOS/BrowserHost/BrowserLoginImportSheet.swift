import AppKit
import SwiftUI

struct BrowserLoginImportSheet: View {
    let request: BrowserLoginImportRequest
    var applicationSupport = BrowserLoginImport.applicationSupport
    let onImport: (BrowserLoginImport.Profile, [String], Bool) async throws -> Void
    let onDone: () -> Void
    var defaultBrowser: () -> String? = BrowserLoginImport.defaultBrowserID
    @State private var choices: [BrowserLoginImport.Choice]?
    @State private var icons: [String: NSImage] = [:]
    @State private var choiceID: String?
    @State private var sites: [BrowserLoginImport.Site]?
    @State private var chosen: Set<String> = []
    @State private var search = ""
    @State private var failure: String?
    @State private var isImporting = false
    @State private var importsHistory = true
    @FocusState private var isSearchFocused: Bool

    private var choice: BrowserLoginImport.Choice? { choices?.first { $0.id == choiceID } }
    private var profile: BrowserLoginImport.Profile? {
        if case .profile(let profile) = choice { profile } else { nil }
    }
    private var offersHistory: Bool { profile?.history != nil && request.scope != .temporary }
    private var withHistory: Bool { importsHistory && offersHistory }

    var body: some View {
        VStack(spacing: 0) {
            Text(L10n.string("Import from Another Browser"))
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let choices, choices.isEmpty {
                    Text(L10n.string("No browser to import from was found on this Mac. Sign-ins import from Chromium and Firefox browsers such as Whale, Chrome, Arc, Comet and Zen."))
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Picker(L10n.string("Browser"), selection: $choiceID) {
                        ForEach(choices ?? []) { choice in
                            Label { Text(choice.title) } icon: { icon(for: choice.browser) }
                                .tag(Optional(choice.id))
                        }
                    }
                    .fixedSize()
                    if case .unreadable(let browser) = choice {
                        permission(for: browser)
                    } else {
                        profileContent
                    }
                }
                if let failure {
                    Text(failure)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            Divider()
            footer
        }
        .frame(width: 520)
        .background(ParityTheme.canvas)
        .modalKeyboardScope(isBusy: isImporting, back: {
            guard !search.isEmpty else { return false }
            search = ""
            return true
        }, dismiss: onDone)
        .task { await look() }
        .task(id: choiceID) { await loadSites() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard choices?.contains(where: { if case .unreadable = $0 { true } else { false } }) == true else { return }
            Task { await look() }
        }
    }

    private var scopeText: String {
        switch request.scope {
        case .task:
            L10n.string("The sites you choose open signed in, in this task and in new tasks. Their cookies already in Yardlet are replaced.")
        case .newTasks:
            L10n.string("The sites you choose open signed in, in new tasks. Their cookies already in Yardlet are replaced.")
        case .named(let name):
            L10n.format("The sites you choose open signed in, in tasks that use the profile “%@”. Their cookies already in that profile are replaced.", name)
        case .temporary:
            L10n.string("The sites you choose open signed in, in this task until its tabs close.")
        }
    }

    @ViewBuilder
    private var profileContent: some View {
        Text(scopeText)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        TextField(L10n.string("Search sites"), text: $search)
            .textFieldStyle(.roundedBorder)
            .focused($isSearchFocused)
            .modalInitialFocus($isSearchFocused)
        siteList
        if !chosen.isEmpty, let service = profile?.browser.keychainService {
            Text(L10n.format("When you import, macOS asks whether Yardlet may use “%@” in your keychain. Allow it to import.", service))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if offersHistory { historyChoice }
    }

    private func permission(for browser: BrowserLoginImport.Browser) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.format("macOS doesn't let Yardlet read %@'s data until you allow it.", browser.name))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(L10n.format("Turn on %@ under Yardlet in Files & Folders, or turn on Yardlet in Full Disk Access. If its profiles don't appear here after that, quit and reopen Yardlet.", browser.name))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(L10n.string("Open Files & Folders…")) { NSWorkspace.shared.open(BrowserLoginImport.filesAndFoldersSettings) }
                Button(L10n.string("Open Full Disk Access…")) { NSWorkspace.shared.open(BrowserLoginImport.fullDiskAccessSettings) }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func look() async {
        let support = applicationSupport
        let preferred = defaultBrowser()
        let found = await Task.detached { BrowserLoginImport.find(in: support, defaultBrowser: preferred) }.value
        for browser in Set(found.choices.map(\.browser)) where icons[browser.name] == nil {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else { continue }
            let image = NSWorkspace.shared.icon(forFile: app.path(percentEncoded: false))
            image.size = NSSize(width: 16, height: 16)
            icons[browser.name] = image
        }
        let previous = choice
        choices = found.choices
        if let previous, !found.choices.contains(where: { $0.id == previous.id }) {
            choiceID = found.choices.first { $0.browser == previous.browser }?.id ?? found.choices.first?.id
        } else if previous == nil {
            choiceID = found.choices.first?.id
        }
    }

    private var historyChoice: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(L10n.string("Import visit history"), isOn: $importsHistory)
                .toggleStyle(.checkbox)
            Text(L10n.format("The profile's whole history from the last %lld days, up to %lld pages, not only the sites above. The address field suggests pages from it.",
                             Int64(BrowserAddressHistory.keptDays), Int64(BrowserAddressHistory.maxPages)))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 20)
        }
        .padding(.top, 4)
    }

    private func icon(for browser: BrowserLoginImport.Browser) -> Image {
        icons[browser.name].map { Image(nsImage: $0) } ?? Image(systemName: "globe")
    }

    private var shownSites: [BrowserLoginImport.Site] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (sites ?? []).filter { text.isEmpty || $0.domain.contains(text) }
    }

    @ViewBuilder
    private var siteList: some View {
        let shown = shownSites
        if sites == nil {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 240)
        } else if shown.isEmpty {
            Text(search.isEmpty ? L10n.string("This profile has no sites with cookies.") : L10n.string("No sites match."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 240)
        } else {
            List(shown) { site in
                Toggle(site.domain, isOn: Binding(
                    get: { chosen.contains(site.domain) },
                    set: { if $0 { chosen.insert(site.domain) } else { chosen.remove(site.domain) } }))
                    .toggleStyle(.checkbox)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            .frame(height: 240)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if isImporting {
                ProgressView().controlSize(.small)
            } else if !chosen.isEmpty {
                Text(chosen.count == 1 ? L10n.string("1 site chosen") : L10n.format("%lld sites chosen", Int64(chosen.count)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(L10n.string("Cancel"), role: .cancel, action: onDone)
            Button(L10n.string("Import"), action: start)
                .modalConfirm()
                .disabled((chosen.isEmpty && !withHistory) || profile == nil || isImporting)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func loadSites() async {
        sites = nil
        chosen = []
        failure = nil
        guard let profile else { return }
        do {
            var found = try await Task.detached { try BrowserLoginImport.sites(in: profile) }.value
            if let site = request.site, let index = found.firstIndex(where: { $0.domain == site }) {
                found.insert(found.remove(at: index), at: 0)
                chosen = [site]
            }
            sites = found
        } catch {
            sites = []
            failure = error.localizedDescription
        }
    }

    private func start() {
        guard let profile else { return }
        let picked = (sites ?? []).map(\.domain).filter(chosen.contains)
        let history = withHistory
        isImporting = true
        failure = nil
        Task {
            do {
                try await onImport(profile, picked, history)
                onDone()
            } catch {
                failure = error.localizedDescription
            }
            isImporting = false
        }
    }
}
