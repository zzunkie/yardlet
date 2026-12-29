import Foundation
import UWP
import WinUI

@MainActor
final class AppStoreConnectPage: ConnectorServicePage {
    let view = ConnectorSetupParts.column(spacing: 14)
    private let center: ConnectorCenter
    private let windowHandle: @MainActor () -> UInt64
    private let keyID = ConnectorField(L10n.string("Key ID")) { ConnectorSetupAssistant.validateAppStoreKeyID($0) }
    private let issuerID = ConnectorField(L10n.string("Issuer ID")) { ConnectorSetupAssistant.validateIssuerID($0) }
    private let individualNote = SettingsGroup.text(L10n.string("An individual key can't reach certificates, profiles, sales and finance, or notarization."))
    private let keys = StackPanel()
    private let question = StackPanel()
    private let choose = SettingsGroup.button("") {}
    private let fileName = MiddleLabel(size: 12, weight: 400)
    private let work = ConnectorWork()
    private let connect = ConversationStyle.prominentButton(L10n.string("Connect")) {}
    private var isTeam = true
    private var keyFile: URL?
    private var lines: [ConnectorManageRow] = []
    private var steps: ConnectorSetupSteps?

    init(center: ConnectorCenter, windowHandle: @escaping @MainActor () -> UInt64) {
        self.center = center
        self.windowHandle = windowHandle
        fileName.useCodeFont()
        let kind = SettingsGroup.choice(named: L10n.string("Key type"), options: [
            ("team", L10n.string("Team key")), ("individual", L10n.string("Individual key"))
        ], selected: "team") { [weak self] in self?.setTeam($0 == "team") }
        kind.horizontalAlignment = .left
        let steps = ConnectorSetupSteps(
            title: L10n.string("Set up App Store Connect"),
            contents: [
                .ascKeyFile: ConnectorSetupParts.column([
                    kind, ConversationStyle.row([choose, fileName.view], shortening: 1, spacing: 8),
                    keyID.view, issuerID.view, individualNote
                ]),
                .ascConnect: ConnectorSetupParts.ending(work.problem, [work.ring, connect])
            ],
            canMark: { $0 == .ascCreateKey }, make: { [weak self] in self?.assistant })
        self.steps = steps
        view.children.append(ConnectorSetupParts.info(AppStoreConnectWords.intro))
        view.children.append(keys)
        view.children.append(question)
        view.children.append(steps.view)
        view.children.append(SettingsGroup.text(L10n.string("Reading comes first: apps, builds, TestFlight, reviews, and App Store versions. Inviting or removing testers, giving a build to a group, answering a review, and submitting for review ask you each time.")))
        choose.click.addHandler { [weak self] _, _ in self?.chooseFile() }
        connect.click.addHandler { [weak self] _, _ in self?.addKey() }
        keyID.onChange = { [weak self] in self?.refresh() }
        issuerID.onChange = { [weak self] in self?.refresh() }
        work.onChange = { [weak self] in self?.refresh() }
    }

    private var assistant: ConnectorSetupAssistant {
        .appStoreConnect(opened: ConnectorSetupSteps.opened, keyChosen: keyFile != nil && keyID.isValid)
    }

    func leave() { work.leave() }

    func refresh() {
        listKeys()
        steps?.title = lines.isEmpty ? L10n.string("Set up App Store Connect") : L10n.string("Add another key")
        steps?.refresh()
        choose.content = keyFile == nil ? L10n.string("Choose .p8 File…") : L10n.string("Choose Another…")
        fileName.show(keyFile?.lastPathComponent ?? "")
        ConnectorSetupParts.show(issuerID.view, when: isTeam)
        ConnectorSetupParts.show(individualNote, when: !isTeam)
        ConnectorSetupParts.enable(connect, keyFile != nil && keyID.isValid && (!isTeam || issuerID.isValid), during: work,
                                   or: keyID.input)
    }

    private func listKeys() {
        let records = center.appStoreConnectKeys
        if records.map(\.id) != lines.map(\.id) {
            keys.children.clear()
            lines = records.map {
                ConnectorManageRow($0, name: L10n.format("Key %@", $0.account ?? ""), startsWithName: true, center: center)
            }
            if !lines.isEmpty { keys.children.append(ConnectorSetupParts.list(lines.map(\.view), inset: 12, radius: 10)) }
        }
        for (record, line) in zip(records, lines) { line.show(record) }
    }

    private func setTeam(_ isTeam: Bool) {
        guard self.isTeam != isTeam else { return }
        self.isTeam = isTeam
        refresh()
    }

    private func chooseFile() {
        Task {
            guard let file = await WindowsFolderPicker.chooseFile(window: windowHandle(),
                                                                  title: L10n.string("Choose the App Store Connect key"),
                                                                  kinds: ["p8"], inDownloads: true), !work.isBusy else { return }
            keyFile = file
            work.show(nil)
            if let id = AppStoreConnectKey.keyID(fromFileName: file.lastPathComponent) { keyID.text = id }
            refresh()
        }
    }

    private func addKey() {
        guard let file = keyFile else { return }
        let id = keyID.text
        let issuer = isTeam ? issuerID.text : nil
        work.run(for: "App Store Connect") { [weak self] in
            guard let self else { return }
            try await self.center.connectAppStoreConnect(keyFile: file, keyID: id, issuerID: issuer)
            if self.keyFile == file { self.keyFile = nil }
            self.keyID.clear(id)
            if let issuer { self.issuerID.clear(issuer) }
            self.askAboutFile(file)
        }
    }

    private func askAboutFile(_ file: URL) {
        question.children.clear()
        let move = ConversationStyle.prominentButton(AppStoreConnectWords.moveToTrash) { [weak self] in
            self?.closeQuestion()
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) { try Trash.move(file) }.value
                } catch {
                    self?.work.show(AppStoreConnectWords.trashFailure(error.localizedDescription))
                }
            }
        }
        question.children.append(ConnectorSetupParts.card([
            SettingsGroup.text(AppStoreConnectWords.trashQuestion(file.lastPathComponent), isTitle: true),
            SettingsGroup.text(AppStoreConnectWords.trashAdvice),
            ConnectorSetupParts.ending(StackPanel(), [
                SettingsGroup.button(L10n.string("Keep the File")) { [weak self] in self?.closeQuestion() }, move
            ])
        ]))
    }

    private func closeQuestion() {
        KeptKeyboard.handOn(from: question, to: keyID.input)
        question.children.clear()
    }
}
