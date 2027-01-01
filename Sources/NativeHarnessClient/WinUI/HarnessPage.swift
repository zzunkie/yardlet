import Foundation
import UWP
import WinUI
import YardletRemote

@MainActor
final class HarnessPage {
    enum Action {
        case back
        case accounts
        case install
        case chooseRuntime
        case chooseHostRuntime(String)
        case signIn(provider: String? = nil)
        case cancelSignIn
        case signInStep(SignInStep)
        case signOut
        case setUpSandbox(CodexSandboxMode)
    }

    struct State: Equatable {
        var harness: HarnessKind
        var heading: Heading
        var isReady: Bool
        var provider: Provider?
        var runtime: Runtime
        var sandbox: CodexSandboxSetup.Phase?
        var usage: Usage?
        var thread: LocalSessionUsageOverview?
    }

    struct Heading: Equatable {
        var accounts: [String]
        var state: AccountAuthState?
        var status = ""
        var defaultLogin: String?
        var isChecking = false
        var button: SignInButton?
        var note: String?
        var offers: SignInOffers?
    }

    enum SignInButton: Equatable { case signIn, signOut, cancel }

    struct Provider: Equatable {
        var connects = false
        var disconnects = false
        var choices: [AccountAddition.Provider] = []
        var chosen: String?
        var note: String?
        var offers: SignInOffers?
        var canCancel = false
    }

    struct Runtime: Equatable {
        struct Version: Equatable {
            var text: String
            var isVerified: Bool
        }

        var row: HarnessSettings.Row
        var path: String?
        var version: Version?
        var bash: WindowsGitBash.Need?
        var reading: [String]
        var choices: [RemoteHarnessRuntime.Choice] = []
        var canChoose = true
        var isOnHost = false
    }

    struct Usage: Equatable {
        var account: String?
        var freshness: String?
        var quotas: [AccountUsageMetric]
        var totals: [AccountUsageMetric]
    }

    let view = StackPanel()
    let back: Button
    private static let logoSize: Double = 42
    private let perform: @MainActor (Action) -> Void
    private let heading = Section()
    private let readiness = Section()
    private let provider = Section()
    private let runtime = Section()
    private let sandbox = Section()
    private let usage = Section()
    private let thread = Section()
    private var shown: State?

    init(perform: @escaping @MainActor (Action) -> Void) {
        self.perform = perform
        view.spacing = 12
        back = SettingsGroup.button(L10n.string("Back")) { perform(.back) }
        let words = SettingsGroup.text(L10n.string("Back"))
        words.foreground = WindowsTheme.text.brush
        back.content = ConversationStyle.row([ConversationStyle.icon(ConversationStyle.Glyph.chevronLeft, size: 9), words])
        try? AutomationProperties.setName(back, L10n.string("Back"))
        back.horizontalAlignment = .left
        view.children.append(back)
        for section in [heading, readiness, provider, runtime, sandbox, usage, thread] { view.children.append(section.view) }
    }

    func show(_ state: State) {
        let old = shown
        shown = state
        if old?.heading != state.heading { draw(state.heading, of: state.harness) }
        if old?.isReady != state.isReady { drawReadiness(state) }
        if old == nil || old?.provider != state.provider { draw(state.provider, of: state.harness) }
        if old?.runtime != state.runtime { draw(state.runtime) }
        if old == nil || old?.sandbox != state.sandbox { draw(state.sandbox, tells: old != nil) }
        if old == nil || old?.usage != state.usage { draw(state.usage) }
        if old == nil || old?.thread != state.thread { draw(state.thread) }
    }

    func close() { shown = nil }

    private func button(_ title: String, _ action: Action) -> Button {
        SettingsGroup.button(title) { [weak self] in self?.perform(action) }
    }

    private func draw(_ state: Heading, of harness: HarnessKind) {
        let grid = Grid()
        grid.columnSpacing = 12
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star])
        let logo = HarnessIcon.tile(for: harness, size: Self.logoSize)
        logo.verticalAlignment = .top
        grid.children.append(logo)
        let action = state.button.map { signInButton($0, of: harness) }
        let accounts = button(SettingsSection.accounts.title, .accounts)

        let words = StackPanel()
        words.spacing = 4
        words.verticalAlignment = .center
        let name = SettingsGroup.text(harness.displayName, isTitle: true)
        name.fontSize = SettingsStyle.titleFontSize
        name.fontWeight = UWP.FontWeight(weight: 600)
        try? AutomationProperties.setHeadingLevel(name, .level2)
        words.children.append(name)
        for account in state.accounts { words.children.append(SettingsGroup.text(account)) }
        if let login = state.defaultLogin {
            let line = SettingsGroup.text(login)
            line.verticalAlignment = .center
            words.children.append(ConversationStyle.row([line] + [action].compactMap { $0 }, shortening: 0, spacing: 8))
        }
        if let note = state.note { words.children.append(SettingsGroup.text(note)) }
        let steps = offers(state.offers)
        if let steps { words.children.append(steps.view) }
        let main = Grid()
        main.columnSpacing = 12
        SidebarStyle.columns(main, [SidebarStyle.star, SidebarStyle.auto])
        main.children.append(words)

        let end = StackPanel()
        end.spacing = 8
        if let auth = state.state {
            end.children.append(Self.label(state.status, auth))
        } else if state.isChecking {
            let ring = ConversationStyle.spinner()
            ring.horizontalAlignment = .right
            end.children.append(ring)
        }
        let buttons = ConversationStyle.row((state.defaultLogin == nil ? [action].compactMap { $0 } : []) + [accounts], spacing: 8)
        buttons.horizontalAlignment = .right
        end.children.append(buttons)
        try? Grid.setColumn(end, 1)
        main.children.append(end)
        SettingsGroup.wrapControl(of: main)
        try? Grid.setColumn(main, 1)
        grid.children.append(main)
        heading.show([grid], controls: [action, accounts].compactMap { $0 } + (steps?.buttons ?? []))
    }

    private func offers(_ offers: SignInOffers?) -> SignInOffersView? {
        guard let offers, offers.hasSteps else { return nil }
        return SignInOffersView(offers) { [weak self] in self?.perform(.signInStep($0)) }
    }

    private func signInButton(_ kind: SignInButton, of harness: HarnessKind) -> Button {
        switch kind {
        case .signIn: button(AccountConnectionPresentation.connectAction(for: harness), .signIn())
        case .signOut: button(AccountConnectionPresentation.disconnectAction(for: harness), .signOut)
        case .cancel: button(L10n.string("Cancel"), .cancelSignIn)
        }
    }

    private static func label(_ words: String, _ state: AccountAuthState) -> StackPanel {
        let (glyph, color) = switch state {
        case .signedIn: ("\u{E930}", SidebarStyle.green)
        case .signedOut: ("\u{E8F8}", ComposerParts.orange)
        case .actionRequired, .paymentRequired: ("\u{E783}", ComposerParts.orange)
        case .unavailable: ("\u{F140}", WindowsTheme.secondaryText)
        case .unknown: ("\u{E9CE}", WindowsTheme.secondaryText)
        }
        let text = SettingsGroup.text(words)
        text.foreground = color.brush
        let label = ConversationStyle.row([SidebarStyle.glyph(glyph, size: 12, color: color), text], spacing: 5)
        label.horizontalAlignment = .right
        return label
    }

    private func drawReadiness(_ state: State) {
        let title = SettingsGroup.text(L10n.string(state.isReady ? "Runtime ready" : "Runtime unavailable"), isTitle: true)
        let row = Self.titleRow("\u{E756}", title,
            trailing: SettingsGroup.text(HarnessConnectionCapabilities.capabilities(for: state.harness).access.title))
        readiness.show([row])
    }

    private func draw(_ state: Provider?, of harness: HarnessKind) {
        guard let state else { return provider.show([]) }
        let badge = Border()
        badge.background = WindowsTheme.subtleFill.brush
        badge.cornerRadius = ConversationStyle.corners(9)
        badge.padding = Thickness(left: 8, top: 2, right: 8, bottom: 3)
        badge.child = SettingsGroup.text(AccountConnectionPresentation.providerBadge(for: harness))
        let content = StackPanel()
        content.spacing = 12
        content.children.append(Self.titleRow("\u{E71B}", SettingsGroup.text(L10n.string("Model provider"), isTitle: true),
                                              trailing: badge))
        content.children.append(SettingsGroup.text(AccountConnectionPresentation.providerTitle(for: harness)))
        var buttons: [Button] = []
        if state.connects { buttons.append(connectButton(state, of: harness)) }
        if state.disconnects { buttons.append(signInButton(.signOut, of: harness)) }
        if state.canCancel { buttons.append(signInButton(.cancel, of: harness)) }
        if !buttons.isEmpty { content.children.append(ConversationStyle.row(buttons, spacing: 8)) }
        if let note = state.note { content.children.append(SettingsGroup.text(note)) }
        let steps = offers(state.offers)
        if let steps { content.children.append(steps.view) }
        provider.show([content], controls: buttons + (steps?.buttons ?? []))
    }

    private func connectButton(_ state: Provider, of harness: HarnessKind) -> Button {
        guard !state.choices.isEmpty else { return signInButton(.signIn, of: harness) }
        let button = SettingsGroup.button(AccountConnectionPresentation.connectAction(for: harness)) {}
        button.flyout = ProviderMenu.make(state.choices, chosen: state.chosen) { [weak self] in
            self?.perform(.signIn(provider: $0))
        }
        return button
    }

    private func draw(_ state: Runtime) {
        let choose = state.isOnHost ? hostChoices(state) : button(L10n.string("Choose…"), .chooseRuntime)
        choose.isEnabled = state.canChoose
        try? AutomationProperties.setName(choose, L10n.string("Select runtime"))
        var controls = [choose]
        if state.row.canInstall {
            controls.insert(HarnessSettings.installButton(state.row.harness) { [weak self] in self?.perform(.install) }, at: 0)
        }
        let content = StackPanel()
        content.spacing = 8
        let title = SettingsGroup.text(L10n.string("Runtime"), isTitle: true)
        title.fontWeight = UWP.FontWeight(weight: 600)
        content.children.append(Self.titleRow("\u{E756}", title, trailing: ConversationStyle.row(controls, spacing: 8)))
        content.children.append(Self.availability(state.row))
        if let words = state.path {
            let path = SettingsGroup.text(words, selectable: true)
            path.fontFamily = ConversationStyle.codeFont()
            content.children.append(path)
        }
        if let version = state.version {
            let words = SettingsGroup.text(version.text)
            if !version.isVerified { words.foreground = ComposerParts.orange.brush }
            content.children.append(words)
        }
        if let bash = state.bash {
            let words = SettingsGroup.text(bash.words)
            if bash.isUrgent { words.foreground = ComposerParts.orange.brush }
            content.children.append(words)
        }
        if state.row.phase == .failed, !state.row.isInstalled, let failure = state.row.failure {
            content.children.append(SettingsGroup.text(failure))
        }
        if state.row.phase == .failed, !state.row.isInstalled,
           let site = HarnessCatalog.descriptor(for: state.row.harness)?.websiteURL {
            let guide = SettingsGroup.button(L10n.string("Installation guide")) { _ = WindowsBrowser.open(site) }
            content.children.append(guide)
            controls.append(guide)
        }
        let reading = StackPanel()
        reading.spacing = 16
        for line in state.reading { reading.children.append(SettingsGroup.text(line)) }
        runtime.show([content] + (state.reading.isEmpty ? [] : [reading]), controls: controls)
    }

    private func draw(_ phase: CodexSandboxSetup.Phase?, tells: Bool) {
        guard let phase else { return sandbox.show([]) }
        defer { if tells { ScreenReader.say([phase.title, phase.details].compactMap(\.self).joined(separator: ". "), from: view) } }
        let buttons = phase.offers.map { mode in
            let button = button(mode.title(after: phase), .setUpSandbox(mode))
            HoverHint.show(mode.hint, on: button)
            return button
        }
        sandbox.show([CodexSandboxNotice.content(phase, size: SettingsStyle.detailFontSize, buttons: buttons)], controls: buttons,
                     instead: back)
    }

    private static func availability(_ row: HarnessSettings.Row) -> StackPanel {
        guard row.phase != .installing else { return HarnessSettings.status(row) }
        let color = row.isInstalled ? SidebarStyle.green : ComposerParts.orange
        let words = SettingsGroup.text(row.isInstalled ? L10n.string("Available") : row.status)
        words.foreground = color.brush
        let mark = SidebarStyle.glyph(row.isInstalled ? "\u{EC61}" : "\u{E783}", size: 12, color: color)
        mark.verticalAlignment = .center
        return ConversationStyle.row([mark, words], spacing: 5)
    }

    private func hostChoices(_ state: Runtime) -> Button {
        let menu = DesignMenus.menu(of: .settingsLook)
        for choice in state.choices {
            let item = ToggleMenuFlyoutItem()
            item.text = choice.label
            item.isChecked = choice.selected
            item.click.addHandler { [weak self] sender, _ in
                (sender as? ToggleMenuFlyoutItem)?.isChecked = choice.selected
                self?.perform(.chooseHostRuntime(choice.id))
            }
            menu.items.append(item)
        }
        let button = SettingsGroup.button(L10n.string("Choose…")) {}
        button.flyout = menu
        return button
    }

    private func draw(_ state: Usage?) {
        guard let state else { return usage.show([]) }
        let content = StackPanel()
        content.spacing = 8
        let title = ConversationStyle.row([SettingsGroup.text(L10n.string("Usage"), isTitle: true)]
            + [state.account].compactMap { $0 }.map { SettingsGroup.text($0) }, shortening: 1, spacing: 8)
        content.children.append(Self.titleRow(nil, title, trailing: SettingsGroup.text(state.freshness ?? "")))
        if !state.quotas.isEmpty {
            let look = LimitLook(size: SettingsStyle.detailFontSize, rowSpacing: 8)
            content.children.append(AccountLimits.bars(state.quotas, look: look))
        }
        for metric in state.totals { content.children.append(AccountLimits.total(metric)) }
        usage.show([content])
    }

    private func draw(_ state: LocalSessionUsageOverview?) {
        guard let state else { return thread.show([]) }
        let content = StackPanel()
        content.spacing = 8
        let title = StackPanel()
        title.spacing = 2
        title.children.append(SettingsGroup.text(L10n.string("Thread usage"), isTitle: true))
        title.children.append(SettingsGroup.text(state.taskTitle))
        content.children.append(Self.titleRow("\u{E9D2}", title))
        for metric in state.metrics { content.children.append(AccountLimits.total(metric)) }
        thread.show([content])
    }

    private static func titleRow(_ glyph: String?, _ title: FrameworkElement, trailing: FrameworkElement? = nil) -> Grid {
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        if let glyph {
            let mark = SidebarStyle.glyph(glyph, size: 14, color: WindowsTheme.accent)
            mark.verticalAlignment = .center
            row.children.append(mark)
        }
        for (column, part) in [title, trailing].enumerated() {
            guard let part else { continue }
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column + 1))
            row.children.append(part)
        }
        if glyph == nil {
            try? Grid.setColumn(title, 0)
            try? Grid.setColumnSpan(title, 2)
        }
        return row
    }

    @MainActor
    private final class Section {
        let view = Border()
        private var controls: [WinUI.Control] = []

        init() {
            view.visibility = .collapsed
        }

        func show(_ contents: [UIElement], controls: [WinUI.Control] = [], instead other: WinUI.Control? = nil) {
            let focused = self.controls.firstIndex { $0.focusState != .unfocused }
            self.controls = controls
            view.visibility = contents.isEmpty ? .collapsed : .visible
            let card = SettingsGroup()
            for content in contents { card.append(content, padding: 15) }
            view.child = contents.isEmpty ? nil : card.view
            guard let focused else { return }
            try? view.updateLayout()
            guard !controls.isEmpty else { return other.map { WindowKeyboard.give(to: $0) } ?? () }
            WindowKeyboard.give(to: controls[min(focused, controls.count - 1)])
        }
    }
}

extension HarnessPage.SignInButton {
    static func offered(for snapshot: HarnessAccountSnapshot?, phase: HarnessSignIn.Phase?) -> Self? {
        if let phase, phase.isRunning { return phase.canCancel ? .cancel : nil }
        guard let snapshot else { return nil }
        return snapshot.canLogin ? .signIn : snapshot.canLogout ? .signOut : nil
    }
}
