import Foundation
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum DiagnosticLogs {
    static func show(from owner: FrameworkElement) {
        guard let folder = WindowsProblemReport.logFolder else { return }
        QAEventLog.shared.write("diagnostic logs: \(FileManager.default.fileExists(atPath: folder.nativePath))")
        guard !FileManager.default.fileExists(atPath: folder.nativePath) else {
            WindowsFileExplorer.open(folder)
            return
        }
        let dialog = AccountDialogs.dialog(title: L10n.string("Yardlet has not written any diagnostic logs yet."), in: owner)
        dialog.content = AccountDialogs.words(L10n.format("They appear in %@ once something is recorded.", folder.nativePath))
        dialog.closeButtonText = L10n.string("OK")
        Task { _ = try? await dialog.showAsync()?.get() }
    }
}
