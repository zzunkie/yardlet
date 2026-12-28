import Foundation

struct MailAccountDraft: Equatable {
    static let otherID = "other"

    var address = ""
    var password = ""
    var chosenPreset: String?
    var custom = MailServerSettings(preset: nil, imapHost: "", imapPort: 993, imapSecurity: .tls, imapUsername: "",
                                    smtpHost: "", smtpPort: 465, smtpSecurity: .tls, smtpUsername: "")

    var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    var serviceOfItsOwn: LocalConnectorService? { MailServerPreset.connectorService(for: trimmedAddress) }

    var presetID: String? {
        chosenPreset ?? MailServerPreset.matching(trimmedAddress)?.id
            ?? (trimmedAddress.contains("@") && serviceOfItsOwn == nil ? Self.otherID : nil)
    }

    var preset: MailServerPreset? { presetID.flatMap(MailServerPreset.preset(id:)) }

    var isOther: Bool { presetID == Self.otherID }

    var settings: MailServerSettings? {
        if let preset { return preset.settings(for: trimmedAddress) }
        guard isOther, !custom.imapHost.isEmpty, !custom.smtpHost.isEmpty,
              [custom.imapPort, custom.smtpPort].allSatisfy({ (1...65_535).contains($0) }) else { return nil }
        var settings = custom
        if settings.imapUsername.isEmpty { settings.imapUsername = trimmedAddress }
        if settings.smtpUsername.isEmpty { settings.smtpUsername = settings.imapUsername }
        return settings
    }

    var normalizedPassword: String { preset?.normalizedPassword(password) ?? password }

    var isComplete: Bool {
        trimmedAddress.contains("@") && !normalizedPassword.isEmpty && settings != nil && serviceOfItsOwn == nil
    }

    var name: String { preset.map { L10n.string($0.name) } ?? trimmedAddress }

    mutating func clear(_ connected: Self) {
        if password == connected.password { password = "" }
        guard address == connected.address else { return }
        address = ""
        chosenPreset = nil
    }

    func assistant(opened: Set<ConnectorSetupAssistant.StepID>) -> ConnectorSetupAssistant {
        .mail(preset, address: trimmedAddress, opened: opened, accountEntered: isComplete)
    }

    var appPasswordStep: ConnectorSetupAssistant.StepID? {
        guard let index = preset?.appPasswordStepIndex, ConnectorSetupAssistant.mailServiceSteps.indices.contains(index) else {
            return nil
        }
        return ConnectorSetupAssistant.mailServiceSteps[index]
    }

    @MainActor
    func connect(in center: ConnectorCenter) async throws {
        guard isComplete, let settings else { return }
        do {
            _ = try await center.addMailAccount(address: trimmedAddress, password: normalizedPassword, settings: settings, name: name)
        } catch {
            throw Refused(message: Self.explanation(for: error, preset: preset))
        }
    }

    struct Refused: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static func explanation(for error: any Error, preset: MailServerPreset?) -> String {
        let reason = error.localizedDescription
        if (error as? MailFailure)?.kind == .signInRequired {
            let hint = preset?.steps.isEmpty == false
                ? L10n.string("Check the app password and that the steps above are done; most services refuse a sign-in until IMAP is turned on and an app password is used.")
                : L10n.string("Check the user name and the app password.")
            return L10n.format("The mail server refused the sign-in (%@).", reason) + " " + hint
        }
        return L10n.format("Yardlet could not reach the mail server (%@).", reason)
    }
}
