import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class BrowserLoginImportDialog {
    private static let width: Double = 480
    private static let listHeight: Double = 240
    private static let batch = 100

    private let request: BrowserLoginImportRequest
    private let perform: @MainActor (BrowserLoginImport.Profile, [String], Bool) async throws -> String
    private let dialog: ContentDialog
    private let fields = ContentControl()
    private let content = ConnectorSetupParts.column(spacing: 12)
    private let picker = Border()
    private let search = TextBox()
    private let list = Border()
    private let history = ConnectorSetupParts.column(spacing: 2)
    private let chosenCount = SettingsGroup.text("")
    private let waiting = ConnectorSetupParts.ring()
    private let problem = ConnectorSetupParts.problem()
    private var choices: [BrowserLoginImport.Choice] = []
    private var profile: BrowserLoginImport.Profile?
    private var sites: [BrowserLoginImport.Site]?
    private var chosen: Set<String> = []
    private var rows = StackPanel()
    private var more: Button?
    private var listed = 0
    private var importsHistory = true
    private var isImporting = false
    private var reads = 0
    private var imported: (notice: String, sites: [String])?

    static func open(_ request: BrowserLoginImportRequest, into profiles: [BrowserTabProfile?], client: BrowserHostClient,
                     over owner: FrameworkElement, done: @escaping @MainActor (_ notice: String, _ sites: [String]) -> Void) {
        guard let root = owner.xamlRoot else { return }
        BrowserLoginImportDialog(request, over: owner) { profile, sites, history in
            try await client.importFromBrowser(profile, sites: sites, history: history, into: profiles, cookies: {
                try BrowserLoginImport.firefoxCookies(in: profile, sites: sites)
            })
        }.show(in: root, done: done)
    }

    private init(_ request: BrowserLoginImportRequest, over owner: FrameworkElement,
                 perform: @escaping @MainActor (BrowserLoginImport.Profile, [String], Bool) async throws -> String) {
        self.request = request
        self.perform = perform
        dialog = AccountDialogs.dialog(title: L10n.string("Import from Another Browser"), in: owner)
    }

    private func show(in root: XamlRoot, done: @escaping @MainActor (String, [String]) -> Void) {
        content.children.append(ConnectorSetupParts.ring())
        content.padding = Thickness(left: 0, top: 0, right: 14, bottom: 2)
        fields.horizontalContentAlignment = .stretch
        fields.horizontalAlignment = .stretch
        fields.isTabStop = false
        fields.content = content
        let scroller = ScrollViewer()
        scroller.width = ContentDialog.width(Self.width, over: root)
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.maxHeight = max(220, Double(root.size.height) - 260)
        scroller.content = fields
        dialog.content = ConnectorSetupParts.column(spacing: 12, [scroller, problem, chosenCount, waiting])
        waiting.horizontalAlignment = .left
        waiting.visibility = .collapsed
        dialog.primaryButtonText = L10n.string("Import")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.isPrimaryButtonEnabled = false
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            self?.start()
        }
        dialog.closing.addHandler { [weak self] _, args in
            if self?.isImporting == true { args?.cancel = true }
        }
        Task {
            Task { await look() }
            _ = try? await dialog.showAsync()?.get()
            if let imported { done(imported.notice, imported.sites) }
        }
    }

    private func look() async {
        choices = await Task.detached { BrowserLoginImport.findOnThisPC() }.value.choices
        content.children.clear()
        let others = SettingsGroup.text(L10n.string(
            "Chrome, Edge and other Chromium browsers aren't offered: on Windows they lock their cookies so that no other app can read them."))
        guard !choices.isEmpty else {
            let words = SettingsGroup.text(L10n.string("No Firefox profile to import from was found on this PC."), isTitle: true)
            content.children.append(words)
            content.children.append(others)
            return
        }
        let searchRow = SearchRow.style(search, words: L10n.string("Search sites"))
        search.textChanged.addHandler { [weak self] _, _ in self?.drawSites() }
        search.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .escape, !self.search.text.isEmpty else { return }
            args.handled = true
            self.search.text = ""
        }
        list.borderBrush = WindowsTheme.separator.brush
        list.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        list.cornerRadius = ConversationStyle.corners(6)
        list.height = Self.listHeight
        let browser = SettingsGroup.picker(
            named: L10n.string("Browser"), options: choices.enumerated().map { (String($0.offset), $0.element.title) },
            selected: "0") { [weak self] in self?.choose(Int($0) ?? 0) }
        browser.horizontalAlignment = .left
        picker.child = browser
        for part in [picker, SettingsGroup.text(request.scope.explanation), searchRow, list, history, others] as [UIElement] {
            content.children.append(part)
        }
        drawHistory()
        choose(0)
        _ = try? search.focus(.programmatic)
    }

    private func drawHistory() {
        let words = SettingsGroup.text(L10n.format(
            "The profile's whole history from the last %lld days, up to %lld pages, not only the sites above. The address field suggests pages from it.",
            Int64(BrowserAddressHistory.keptDays), Int64(BrowserAddressHistory.maxPages)))
        words.margin = Thickness(left: 28, top: 0, right: 0, bottom: 0)
        history.children.append(ConnectorSetupParts.check(L10n.string("Import visit history"), isOn: importsHistory) { [weak self] in
            self?.importsHistory = $0
            self?.changed()
        })
        history.children.append(words)
    }

    private var takesHistory: Bool { importsHistory && offersHistory }
    private var offersHistory: Bool { profile?.history != nil && request.scope != .temporary }

    private func choose(_ index: Int) {
        guard choices.indices.contains(index) else { return }
        reads += 1
        let read = reads
        if case .profile(let chosen) = choices[index] { profile = chosen } else { profile = nil }
        sites = profile == nil ? [] : nil
        chosen = []
        ConnectorSetupParts.show(profile == nil ? BrowserLoginImport.Failure.unreadable.localizedDescription : nil, in: problem)
        ConnectorSetupParts.show(history, when: offersHistory)
        drawSites()
        guard let profile else { return }
        Task {
            var found: [BrowserLoginImport.Site] = [], failure: String?
            do {
                found = try await Task.detached { try BrowserLoginImport.sites(in: profile) }.value
            } catch {
                failure = error.localizedDescription
            }
            guard read == reads else { return }
            if let site = request.site, let index = found.firstIndex(where: { $0.domain == site }) {
                found.insert(found.remove(at: index), at: 0)
                chosen = [site]
            }
            sites = found
            ConnectorSetupParts.show(failure, in: problem)
            drawSites()
        }
    }

    private var shownSites: [BrowserLoginImport.Site] {
        let words = search.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (sites ?? []).filter { words.isEmpty || $0.domain.contains(words) }
    }

    private func drawSites() {
        listed = 0
        more = nil
        if sites == nil {
            list.child = ConnectorSetupParts.ring()
        } else if shownSites.isEmpty {
            let words = SettingsGroup.text(L10n.string(search.text.isEmpty ? "This profile has no sites with cookies." : "No sites match."))
            words.horizontalAlignment = .center
            words.verticalAlignment = .center
            list.child = words
        } else {
            rows = StackPanel()
            rows.padding = Thickness(left: 12, top: 6, right: 12, bottom: 6)
            let scroller = ScrollViewer()
            scroller.verticalScrollBarVisibility = .auto
            scroller.horizontalScrollBarVisibility = .disabled
            scroller.content = rows
            list.child = scroller
            addSites()
        }
        changed()
    }

    private func addSites() {
        let continues = more != nil, all = shownSites
        if continues { rows.children.removeAtEnd() }
        more = nil
        var first: CheckBox?
        for site in all.dropFirst(listed).prefix(Self.batch) {
            let box = ConnectorSetupParts.check(site.domain, isOn: chosen.contains(site.domain)) { [weak self] isOn in
                guard let self else { return }
                if isOn { self.chosen.insert(site.domain) } else { self.chosen.remove(site.domain) }
                self.changed()
            }
            box.minHeight = 24
            box.fontSize = 13
            box.padding = Thickness(left: 8, top: 3, right: 0, bottom: 0)
            rows.children.append(box)
            first = first ?? box
        }
        if continues {
            try? rows.updateLayout()
            _ = try? first?.focus(.programmatic)
        }
        listed = min(listed + Self.batch, all.count)
        guard listed < all.count else { return }
        let button = SettingsGroup.button(L10n.format("Show %lld more", Int64(min(Self.batch, all.count - listed)))) { [weak self] in
            self?.addSites()
        }
        rows.children.append(button)
        more = button
    }

    private func changed() {
        dialog.isPrimaryButtonEnabled = profile != nil && !isImporting && (!chosen.isEmpty || takesHistory)
        if fields.isEnabled == isImporting { fields.isEnabled = !isImporting }
        ConnectorSetupParts.show(waiting, when: isImporting)
        ConnectorSetupParts.show(isImporting || chosen.isEmpty ? nil : chosen.count == 1 ? L10n.string("1 site chosen")
                                     : L10n.format("%lld sites chosen", Int64(chosen.count)), in: chosenCount)
    }

    private func start() {
        guard let profile, !isImporting else { return }
        let picked = (sites ?? []).map(\.domain).filter(chosen.contains), history = takesHistory
        isImporting = true
        ConnectorSetupParts.show(nil, in: problem)
        changed()
        Task {
            do {
                imported = (try await perform(profile, picked, history), picked)
                QAEventLog.shared.write("browser import: \(picked.count) sites\(history ? " and the history" : "")")
            } catch {
                ConnectorSetupParts.show(error.localizedDescription, in: problem)
                QAEventLog.shared.write("browser import failed")
            }
            isImporting = false
            changed()
            if imported != nil {
                try? dialog.hide()
            } else if WindowKeyboard.mayMove(in: search) {
                _ = try? search.focus(.programmatic)
            }
        }
    }
}
