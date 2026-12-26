import AppKit

extension QuitConfirmation {
    @MainActor
    func alert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: quitButton)
        alert.addButton(withTitle: L10n.string("Cancel"))
        return alert
    }
}
