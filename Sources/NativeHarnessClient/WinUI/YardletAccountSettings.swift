import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class YardletAccountSettings {
    let view = StackPanel()
    var onOpen: (String) -> Void = { _ in }
    var onSummary: (String) -> Void = { _ in }
    var onBusy: (Bool) -> Void = { _ in }
    var isHeld = false {
        didSet { if isHeld != oldValue { drawMacs() } }
    }
    private(set) var summary = ""
    private let service: RemoteControlService
    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let isPart: Bool
    private let accountRow: Grid
    private let accountSpacing: Double
    private var detail = TextBlock()
    private let accessory = StackPanel()
    private let notes = StackPanel()
    private let macsPanel = StackPanel()
    private var macs: [RemoteAccountClient.Mac] = []
    private var isLoadingMacs = false
    private var macLoads = 0
    private var macError: String?
    private var number: String?
    private var connectingRoom: String? {
        didSet { onBusy(connectingRoom != nil) }
    }
    private var attempt: Task<Void, Never>?
    private var cancelPlace = NewPlace()
    private var loadedAccountID: String?
    private var copied: URL?
    private let copiedWords = SettingsGroup.text(L10n.string("Copied"))
    private var copies = 0
    private var drawn: State?
    private var drawnMacs: MacList?
    private var generation = 0

    init(service: RemoteControlService, directory: RemoteHostDirectory, log: QAEventLog, isPart: Bool = false) {
        self.isPart = isPart
        self.service = service
        self.directory = directory
        self.log = log
        KeyboardRest.prepare(accessory)
        accessory.orientation = .horizontal
        accessory.spacing = 6
        copiedWords.verticalAlignment = .center
        let (row, detail) = SettingsGroup.row(title: L10n.string("Account"), control: accessory)
        self.detail = detail
        SettingsGroup.offerSelection(on: detail)
        accountRow = row
        accountSpacing = row.columnSpacing
        let content = StackPanel()
        content.spacing = 8
        content.children.append(row)
        notes.spacing = 2
        (row.children.getAt(0) as? StackPanel)?.children.append(notes)
        macsPanel.spacing = 8
        content.children.append(macsPanel)
        view.children.append(SettingsGroup([content]).view)
        view.onLeavingPage { [weak self] in self?.attempt?.cancel() }
        if isPart {
            view.loaded.addHandler { [weak self] _, _ in Task { await self?.loadMacs() } }
        }
        follow()
    }

    func show() {
        Task {
            await service.refreshAccountPage()
            if service.account != nil { await loadMacs() }
        }
    }

    private struct State: Equatable {
        var accountID: String?
        var accountName: String?
        var providers: [String]
        var providersRead: Bool?
        var signingIn: Bool
        var error: String?
        var errorCode: String?
        var browserURL: URL?
        var isEnabled: Bool
        var paired: [String]
    }

    private func follow() {
        generation += 1
        let current = generation
        let state = withObservationTracking {
            State(accountID: service.account?.id, accountName: service.account.map(Self.name(of:)),
                  providers: service.accountProviders, providersRead: service.accountProvidersRead,
                  signingIn: service.isSigningIn, error: service.accountError,
                  errorCode: service.accountErrorCode, browserURL: service.browserSignInURL,
                  isEnabled: service.isEnabled, paired: directory.hosts.map(\.id))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        if state != drawn {
            drawn = state
            draw(state)
        }
        let summary = state.accountName ?? L10n.string("Not signed in")
        if summary != self.summary {
            self.summary = summary
            onSummary(summary)
        }
        if state.accountID != loadedAccountID {
            loadedAccountID = state.accountID
            attempt?.cancel()
            macLoads += 1
            isLoadingMacs = false
            macs = []
            macError = nil
            if state.accountID != nil, !isPart || view.isLoaded { Task { await loadMacs() } }
        }
        drawMacs()
    }

    private func draw(_ state: State) {
        let held = KeptKeyboard(in: accessory)
        WholeWords.show(Self.detail(state), in: detail)
        detail.foreground = (state.error == nil ? WindowsTheme.secondaryText : Self.warning).brush
        detail.visibility = .visible
        if isPart {
            accountRow.visibility = state.accountID == nil ? .visible : .collapsed
            let isOffered = state.accountID != nil || !state.providers.isEmpty || state.error != nil
            view.visibility = isOffered ? .visible : .collapsed
        }
        accessory.children.clear()
        if state.accountID != nil {
            let signOut = SettingsGroup.button(L10n.string("Sign out")) { [weak self] in
                guard !state.signingIn else { return }
                Task { await self?.service.signOut() }
            }
            PressUnderWay.show(state.signingIn, on: signOut)
            accessory.children.append(signOut)
        } else if !state.providers.isEmpty {
            for provider in state.providers {
                let title = L10n.format("Sign in with %@", Self.providerName(provider))
                let button = SettingsGroup.button(title) { [weak self] in
                    guard !state.signingIn else { return }
                    self?.log.write("yardlet account: sign in with \(provider)")
                    Task { await self?.service.signIn(with: provider) }
                }
                KeptKeyboard.name(button, "sign in \(provider)")
                PressUnderWay.show(state.signingIn, on: button)
                accessory.children.append(button)
            }
        } else if state.providersRead == nil {
            let ring = ProgressRing()
            ring.width = 16
            ring.height = 16
            accessory.children.append(ring)
        }
        if accessory.children.size == 0 {
            accountRow.columnSpacing = 0
        } else if (try? Grid.getRow(accessory)) != 1 {
            accountRow.columnSpacing = accountSpacing
        }
        if let held, !held.returns(to: accessory) { KeyboardRest.take(in: accessory) }
        let heldNote = KeptKeyboard(in: notes)
        defer { if let heldNote, !heldNote.returns(to: notes) { KeyboardRest.take(in: accessory) } }
        (copiedWords.parent as? StackPanel)?.children.clear()
        notes.children.clear()
        if let url = state.browserURL {
            let row = StackPanel()
            row.orientation = .horizontal
            row.spacing = 8
            row.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
            row.children.append(SettingsGroup.button(L10n.string("Copy link")) { [weak self] in self?.copy(url) })
            ConnectorSetupParts.show(copiedWords, when: copied == url)
            row.children.append(copiedWords)
            notes.children.append(row)
        }
        if let error = state.error {
            let failure = PrivateFeedbackContext.Failure(kind: "yardletSignIn", code: state.errorCode)
            notes.children.append(FeedbackDialog.link {
                FeedbackDialog.open(.problem(surface: .settings, harness: nil, failure: failure, message: error), from: $0)
            })
        }
        if state.accountID != nil, state.isEnabled {
            notes.children.append(SettingsGroup.text(L10n.string("Computers signed in to this account can connect to this one.")))
        }
        if !state.isEnabled, !isPart {
            notes.children.append(SettingsGroup.text(L10n.string("Turn on remote connections to connect to this computer from another device.")))
        }
        notes.visibility = notes.children.size == 0 ? .collapsed : .visible
        guard !isPart else { return }
        log.write("yardlet account: \(state.accountID == nil ? "signed out" : "signed in")\(state.browserURL == nil ? "" : ", waiting for the browser")")
    }

    private static func detail(_ state: State) -> String {
        if let error = state.error { return error }
        if let name = state.accountName { return name }
        if state.browserURL != nil { return L10n.string("Finish signing in in your browser.") }
        switch state.providersRead {
        case false?: return L10n.string("Can't reach the Yardlet server")
        case true? where state.providers.isEmpty: return L10n.string("This Yardlet server doesn't offer sign-in.")
        default: return L10n.string("Find your computers and connect to them from here.")
        }
    }

    private static let warning = ThemeColor(light: .rgb(0.80, 0.36, 0.13), dark: .rgb(0.96, 0.58, 0.32))

    private static func name(of account: RemoteAccountClient.Account) -> String {
        [providerName(account.provider), account.name].compactMap { $0 }.joined(separator: " · ")
    }

    private static func providerName(_ provider: String) -> String {
        switch provider {
        case "github": "GitHub"
        case "google": "Google"
        default: provider
        }
    }

    private func copy(_ url: URL) {
        let package = DataPackage()
        guard (try? package.setText(url.absoluteString)) != nil else { return }
        let options = ClipboardContentOptions()
        options.isAllowedInHistory = false
        options.isRoamable = false
        guard (try? Clipboard.setContentWithOptions(package, options)) == true else { return }
        copied = url
        ConnectorSetupParts.show(copiedWords, when: true)
        copies += 1
        let current = copies
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.copies == current else { return }
            self.copied = nil
            ConnectorSetupParts.show(self.copiedWords, when: false)
        }
    }

    private func loadMacs() async {
        guard let account = service.account?.id, !isLoadingMacs else { return }
        macLoads += 1
        let load = macLoads
        isLoadingMacs = true
        macError = nil
        drawMacs()
        let found: [RemoteAccountClient.Mac]?
        do {
            found = try await service.otherAccountMacs()
        } catch {
            found = nil
        }
        guard load == macLoads else { return }
        isLoadingMacs = false
        guard service.account?.id == account, loadedAccountID == account else {
            drawMacs()
            return
        }
        macs = found ?? []
        macError = found == nil ? L10n.string("Couldn't load the computers on your account. Try refreshing.") : nil
        log.write("yardlet account computers: \(macs.count)")
        drawMacs()
    }

    private struct MacList: Equatable {
        let account: String?
        let macs: [RemoteAccountClient.Mac]
        let available: [RemoteAccountClient.Mac]
        let isLoading: Bool
        let isHeld: Bool
        let connectingRoom: String?
        let number: String?
        let error: String?
    }

    private func drawMacs() {
        let paired = Set(directory.hosts.map(\.hostKey))
        let available = macs.filter { !paired.contains($0.macKey) }
        let now = MacList(account: service.account?.id, macs: macs, available: available, isLoading: isLoadingMacs,
                          isHeld: isHeld, connectingRoom: connectingRoom, number: number, error: macError)
        guard now != drawnMacs else { return }
        drawnMacs = now
        let held = KeptKeyboard(in: macsPanel)
        defer { held?.restore(in: macsPanel) }
        macsPanel.children.clear()
        guard service.account != nil else {
            macsPanel.visibility = .collapsed
            return
        }
        macsPanel.visibility = .visible
        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        header.margin = Thickness(left: 0, top: 6, right: 0, bottom: 0)
        let title = SettingsGroup.text(L10n.string("Computers on your account"), isTitle: true)
        title.verticalAlignment = .center
        header.children.append(title)
        let refresh = ComposerParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh"), size: 13,
                                               foreground: WindowsTheme.text, fill: nil, radius: 6)
        refresh.click.addHandler { [weak self] _, _ in Task { await self?.loadMacs() } }
        refresh.isEnabled = connectingRoom == nil
        PressUnderWay.show(isLoadingMacs, on: refresh)
        try? Grid.setColumn(refresh, 1)
        header.children.append(refresh)
        macsPanel.children.append(header)
        if isLoadingMacs, macs.isEmpty {
            let spinner = ConversationStyle.spinner(size: 16)
            spinner.horizontalAlignment = .left
            try? AutomationProperties.setName(spinner, L10n.string("Loading…"))
            macsPanel.children.append(spinner)
        } else if available.isEmpty, macError == nil {
            macsPanel.children.append(SettingsGroup.text(L10n.string("No more computers to connect on this account.")))
        }
        for mac in available {
            let control: Button
            if connectingRoom == mac.room {
                control = SettingsGroup.button(L10n.string("Cancel")) { [weak self] in
                    guard let self, self.cancelPlace.takesPress else { return }
                    self.cancelPlace.appear()
                    self.attempt?.cancel()
                }
            } else {
                control = SettingsGroup.button(L10n.string("Connect")) { [weak self] in self?.connect(mac) }
                control.isEnabled = connectingRoom == nil && !isHeld
                try? AutomationProperties.setName(control, L10n.format("Connect to %@", mac.name))
            }
            KeptKeyboard.name(control, "connect \(mac.room)")
            let isConnecting = connectingRoom == mac.room
            let parts: [UIElement] = isConnecting ? [ConversationStyle.spinner(size: 16), control] : [control]
            let row = SettingsGroup.row(title: mac.name, description: isConnecting ? L10n.string("Connecting…") : nil,
                                        control: ConversationStyle.row(parts, spacing: 8)).row
            macsPanel.children.append(RemoteDeviceMark.beside(row, RemoteDeviceMark.computer))
        }
        if let number {
            macsPanel.children.append(SettingsGroup.text(
                L10n.format("Confirm %@ on the other computer or on a phone already connected to it.", number)))
        }
        if let macError { macsPanel.children.append(SettingsGroup.text(macError)) }
    }

    private func connect(_ mac: RemoteAccountClient.Mac) {
        guard connectingRoom == nil, !isHeld, cancelPlace.takesPress else { return }
        connectingRoom = mac.room
        cancelPlace.appear()
        number = nil
        macError = nil
        drawMacs()
        log.write("yardlet account: connecting to \(QAEventLog.masked(mac.name))")
        attempt = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.connectingRoom = nil
                self.number = nil
                self.drawMacs()
            }
            do {
                let host = try await self.directory.connect(to: mac, service: self.service) { code in
                    Task { @MainActor [weak self] in
                        guard let self, self.connectingRoom == mac.room else { return }
                        self.number = code
                        self.drawMacs()
                    }
                }
                guard !Task.isCancelled else { return }
                self.log.write("yardlet account: connected to \(QAEventLog.masked(mac.name))")
                self.onOpen(host.id)
            } catch let failure as RemoteHostDirectory.PairingFailure {
                if !Task.isCancelled { self.macError = failure.message }
            } catch {
                guard !Task.isCancelled else { return }
                self.macError = switch error as? RemoteHostConnection.LinkFailure {
                case .refused?: L10n.format("%@ didn't accept the connection.", mac.name)
                case let .declined(reason)? where reason.code == .linkUnavailable || reason.code == .notAllowed:
                    L10n.string("Check that both computers are signed in to the same Yardlet account.")
                case .expired?: L10n.string("The connection request expired. Try again.")
                case .unreachable(RemoteRelayClient.proxyWantsSignIn)?:
                    RemoteHostDirectory.PairingFailure.proxyWantsSignIn(mac.name).message
                default: L10n.format("Can't reach %@. Check that it's awake and that remote connections are on.", mac.name)
                }
                self.log.write("yardlet account: connection failed: \(QAEventLog.masked(self.macError ?? ""))")
            }
        }
    }
}
