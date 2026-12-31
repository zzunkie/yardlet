import Foundation
import UWP
import WinUI

@MainActor
final class ConnectorQuestion {
    let view = StackPanel()
    private let asker: Button

    init(from asker: Button) {
        self.asker = asker
        ConnectorSetupParts.show(view, when: false)
    }

    func ask(_ title: String, _ words: String, action: String, then perform: @escaping @MainActor () -> Void) {
        view.children.clear()
        view.children.append(ConnectorSetupParts.card([
            SettingsGroup.text(title, isTitle: true),
            SettingsGroup.text(words),
            ConnectorSetupParts.ending(StackPanel(), [
                SettingsGroup.button(L10n.string("Cancel")) { [weak self] in self?.close() },
                SettingsGroup.button(action) { [weak self] in
                    self?.close()
                    perform()
                }
            ])
        ]))
        ConnectorSetupParts.show(view, when: true)
    }

    func close() {
        KeptKeyboard.handOn(from: view, to: asker)
        view.children.clear()
        ConnectorSetupParts.show(view, when: false)
    }
}
