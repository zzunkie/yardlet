import Foundation
import UWP
import WinUI

@MainActor
enum HostRemoval {
    static func question(_ name: String, isGoneThere: Bool = false, over root: XamlRoot?) -> ContentDialog {
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", name)
        dialog.content = words(isGoneThere: isGoneThere)
        dialog.primaryButtonText = L10n.string("Remove")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: root)
        return dialog
    }

    private static func words(isGoneThere: Bool) -> String {
        [isGoneThere ? L10n.string("Its window closes and this computer forgets it.")
            : L10n.string("Its window closes and this computer forgets it. When it can be reached now, it forgets this computer too; otherwise remove this computer in its Settings › Remote."),
         L10n.string("Messages you wrote for it but have not sent are deleted.")].joined(separator: "\n\n")
    }
}
