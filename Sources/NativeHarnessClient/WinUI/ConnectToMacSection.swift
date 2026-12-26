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
    private let log: QAEventLog
    private let linkField = TextBox()
    private lazy var connectButton = ConversationStyle.prominentButton(L10n.string("Connect")) { [weak self] in self?.connect() }
    private let outcomeHolder = Border()
    private let pairedMacs: PairedMacsList
    private var isConnecting = false {
        didSet { showButton() }
    }

    init(directory: RemoteHostDirectory, log: QAEventLog) {
        self.directory = directory
        self.log = log
        pairedMacs = PairedMacsList(directory: directory, log: log)

        let content = StackPanel()
        content.spacing = 12
        content.children.append(SettingsGroup.text(L10n.string("Follow and drive another computer's tasks here. On that computer, open Settings › Remote, choose Pair…, then Copy link, and paste the link below.")))
        let entry = Grid()
        entry.columnSpacing = 8
        SidebarStyle.columns(entry, [SidebarStyle.star, SidebarStyle.auto])
        linkField.placeholderText = "yardlet-remote://pair?…"
        try? AutomationProperties.setName(linkField, L10n.string("Connection link"))
        linkField.textChanged.addHandler { [weak self] _, _ in self?.showButton() }
        entry.children.append(linkField)
        connectButton.verticalAlignment = .stretch
        try? Grid.setColumn(connectButton, 1)
        entry.children.append(connectButton)
        content.children.append(entry)
        content.children.append(outcomeHolder)
        show(.none)
        showButton()
        view.children.append(SettingsGroup([content]).view)

        pairedMacs.onOpen = { [weak self] hostID in self?.onOpen(hostID) }
        pairedMacs.onRemove = { [weak self] hostID in self?.onRemove(hostID) }
        view.children.append(pairedMacs.view)
        followHosts()
    }

    func focusLink() {
        _ = try? linkField.focus(.programmatic)
    }

    func connect(link: URL) {
        linkField.text = link.absoluteString
        show(.none)
        focusLink()
    }

    private func followHosts() {
        let hosts = withObservationTracking {
            directory.hosts
        } onChange: { [weak self] in
            Task { @MainActor in self?.followHosts() }
        }
        pairedMacs.show(hosts)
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
        connectButton.isEnabled = !isConnecting && !linkField.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func connect() {
        guard connectButton.isEnabled else { return }
        let link = linkField.text
        isConnecting = true
        show(.connecting)
        log.write("remote pairing")
        Task {
            defer { isConnecting = false }
            do {
                let host = try await directory.pair(link: link)
                log.write("remote paired: \(QAEventLog.masked(host.name))")
                linkField.text = ""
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
