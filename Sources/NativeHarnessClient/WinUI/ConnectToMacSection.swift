import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class ConnectToMacSection {
    let view = StackPanel()
    var onOpen: (String) -> Void = { _ in }
    var onRemove: (String) -> Void = { _ in }

    private enum Outcome {
        case none
        case connecting
        case failed(String)
    }

    private let directory: RemoteHostDirectory
    private let service: RemoteControlService?
    private let account: YardletAccountSettings?
    private let log: QAEventLog
    private let linkField = TextBox()
    private lazy var connectButton = ConversationStyle.prominentButton(L10n.string("Connect")) { [weak self] in self?.connect() }
    private let outcomeHolder = Border()
    private let linkForm = StackPanel()
    private var linkToggle: ToggleButton?
    private var isLinkOpen = false
    private var isSignedIn = false
    private var isLinkingAccount = false {
        didSet { showButton() }
    }
    private let pairedMacs: PairedMacsList
    private var isConnecting = false {
        didSet {
            showButton()
            account?.isHeld = isConnecting
        }
    }

    init(directory: RemoteHostDirectory, service: RemoteControlService?, log: QAEventLog) {
        self.directory = directory
        self.service = service
        account = service.flatMap { service in
            service.relayURL == nil ? nil : YardletAccountSettings(service: service, directory: directory, log: log, isPart: true)
        }
        self.log = log
        pairedMacs = PairedMacsList(directory: directory, log: log)

        if let account {
            account.view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 12)
            account.onOpen = { [weak self] hostID in self?.onOpen(hostID) }
            account.onBusy = { [weak self] isBusy in self?.isLinkingAccount = isBusy }
            view.children.append(account.view)
        }
        linkForm.spacing = 12
        linkForm.children.append(SettingsGroup.text(L10n.string("Follow and drive another computer's tasks here. On that computer, open Settings › Remote, choose Pair…, then Copy link, and paste the link below.")
            + " " + HostWords.linuxPairing))
        let entry = Grid()
        entry.columnSpacing = 8
        SidebarStyle.columns(entry, [SidebarStyle.star, SidebarStyle.auto])
        linkField.placeholderText = "yardlet-remote://pair?…"
        ConnectorSetupParts.compact(linkField)
        try? AutomationProperties.setName(linkField, L10n.string("Connection link"))
        linkField.textChanged.addHandler { [weak self] _, _ in self?.showButton() }
        linkField.paste.addHandler { [weak self] _, args in
            guard let self, let args, !args.handled, let text = WindowsClipboard.text(window: 0) else { return }
            let link = RemoteHostDirectory.joined(link: text)
            guard link != text, !link.isEmpty else { return }
            args.handled = true
            self.linkField.selectedText = link
            try? self.linkField.select(self.linkField.selectionStart + self.linkField.selectionLength, 0)
        }
        DroppedWords.replace(in: linkField, reading: RemoteHostDirectory.joined(link:))
        linkField.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .enter else { return }
            args.handled = true
            self.connect()
        }
        entry.children.append(linkField)
        connectButton.verticalAlignment = .stretch
        try? Grid.setColumn(connectButton, 1)
        entry.children.append(connectButton)
        linkForm.children.append(entry)
        linkForm.children.append(outcomeHolder)
        show(.none)
        showButton()
        let title = L10n.string("Use a connection link")
        let fold = ConnectorSetupParts.fold(SettingsGroup.text(title, isTitle: true), name: title, isOpen: false, linkForm) {
            [weak self] isOpen in self?.isLinkOpen = isOpen
        }
        linkToggle = fold.children.getAt(0) as? ToggleButton
        view.children.append(SettingsGroup([fold]).view)

        pairedMacs.onOpen = { [weak self] hostID in self?.onOpen(hostID) }
        pairedMacs.onRemove = { [weak self] hostID in self?.onRemove(hostID) }
        view.children.append(pairedMacs.view)
        followHosts()
        showLinkForm()
        followAccount()
    }

    func focus() {
        if isSignedIn, !isLinkOpen { _ = try? linkToggle?.focus(.programmatic) } else { focusLink() }
    }

    private func focusLink() {
        _ = try? linkField.focus(.programmatic)
    }

    private func openLinkForm() {
        isLinkOpen = true
        linkToggle?.isChecked = true
        showLinkForm()
    }

    private func showLinkForm() {
        if let linkToggle { ConnectorSetupParts.show(linkToggle, when: isSignedIn) }
        ConnectorSetupParts.show(linkForm, when: !isSignedIn || isLinkOpen)
    }

    private func followAccount() {
        guard account != nil, let service else { return }
        let signedIn = withObservationTracking {
            service.account != nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAccount() }
        }
        guard signedIn != isSignedIn else { return }
        isSignedIn = signedIn
        if signedIn, isConnecting || !linkField.text.isEmpty { openLinkForm() } else { showLinkForm() }
    }

    func connect(link: URL) {
        openLinkForm()
        try? view.updateLayout()
        linkField.text = link.absoluteString
        if !isConnecting { show(.none) }
        focusLink()
    }

    private func followHosts() {
        let (hosts, removing) = withObservationTracking {
            (directory.hosts.map { saved in
                var host = saved
                if let name = directory.liveModel(saved.id)?.name { host.name = name }
                return host
            }, directory.removing)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followHosts() }
        }
        pairedMacs.show(hosts, removing: removing)
    }

    private func show(_ outcome: Outcome) {
        switch outcome {
        case .none:
            outcomeHolder.child = SettingsGroup.text(L10n.string("The link works once, for 5 minutes. Pair once while both computers are together; from then on this computer connects on the same network, over Tailscale or through the Yardlet server."))
        case .connecting:
            outcomeHolder.child = ConversationStyle.row([ConversationStyle.spinner(size: 14),
                                                         SettingsGroup.text(L10n.string("Connecting…"))])
        case let .failed(message):
            let words = SettingsGroup.text(message)
            words.foreground = ComposerParts.orange.brush
            outcomeHolder.child = words
        }
    }

    private func showButton() {
        let hasLink = !linkField.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        PressUnderWay.show(isConnecting, on: connectButton)
        guard !isConnecting else { return }
        let canConnect = hasLink && !isLinkingAccount
        if !canConnect { KeptKeyboard.handOn(from: connectButton, to: linkField) }
        connectButton.isEnabled = canConnect
    }

    private func connect() {
        guard connectButton.isEnabled, !isConnecting else { return }
        let link = linkField.text
        isConnecting = true
        show(.connecting)
        log.write("remote pairing")
        Task {
            defer { isConnecting = false }
            do {
                let host = try await directory.pair(link: link)
                log.write("remote paired: \(QAEventLog.masked(host.name))")
                if linkField.text == link { linkField.text = "" }
                show(.none)
                onOpen(host.id)
            } catch let failure as RemoteHostDirectory.PairingFailure {
                log.write("remote pairing failed: \(QAEventLog.masked(failure.message))")
                show(.failed(failure.message))
            } catch {
                show(.failed(error.localizedDescription))
            }
        }
    }
}
