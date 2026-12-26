import Foundation
import WinUI

@MainActor
final class WaitingButton {
    let view = Border()
    private let button: Button
    private var reason: String?

    init(_ button: Button) {
        self.button = button
        button.horizontalAlignment = .stretch
        view.background = ComposerParts.clear
        view.child = button
    }

    func show(isReady: Bool, reason: String?) {
        button.isEnabled = isReady
        let reason = isReady ? nil : reason
        guard reason != self.reason else { return }
        self.reason = reason
        try? ToolTipService.setToolTip(view, reason)
        try? AutomationProperties.setHelpText(button, reason ?? "")
    }
}
