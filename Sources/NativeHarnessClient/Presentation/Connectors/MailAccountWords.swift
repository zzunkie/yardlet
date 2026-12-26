import Foundation

enum MailAccountWords {
#if os(Windows)
    static var intro: String {
        L10n.string("Yardlet signs in to your mail server itself with an app password, which stays on this computer, sealed for your Windows account. Mail is read from the server and kept in memory only.")
    }

    static var connecting: String {
        L10n.string("Yardlet signs in to the mail server once to check it, and keeps the password on this computer, sealed for your Windows account.")
    }

    static var removing: String {
        L10n.string("Agents read and draft with this account's tools, and sending asks you each time. Removing the account deletes its password from this computer; delete the app password at the service too.")
    }

    static let bridgeCertificate =
        "In Bridge's settings, export its TLS certificate, open the file, and install it for your account under Trusted Root Certification Authorities."
#else
    static var intro: String {
        L10n.string("Yardlet signs in to your mail server itself with an app password, which stays in your keychain. Mail is read from the server and kept in memory only.")
    }

    static var connecting: String {
        L10n.string("Yardlet signs in to the mail server once to check it, and keeps the password in your keychain.")
    }

    static var removing: String {
        L10n.string("Agents read and draft with this account's tools, and sending asks you each time. Removing the account deletes its password from the keychain; delete the app password at the service too.")
    }

    static let bridgeCertificate = "In Bridge's settings, export its TLS certificate and add it to Keychain Access as trusted."
#endif

    static func serviceOfItsOwn(_ service: LocalConnectorService) -> String {
        L10n.format("%@ accounts connect through their own sign-in, which reads them better. Choose %@ in the list of connectors.",
                    service.name, service.name)
    }

    static var gmail: String {
        L10n.string("An app password connects Mailbox and basic mail_* tools without Google Cloud setup. For full Gmail tools, use the Google connector. Some Workspace organizations disable app passwords.")
    }

    static func servers(of preset: MailServerPreset) -> String {
        "\(preset.imap.host):\(preset.imap.port) · \(preset.smtp.host):\(preset.smtp.port)"
    }
}
