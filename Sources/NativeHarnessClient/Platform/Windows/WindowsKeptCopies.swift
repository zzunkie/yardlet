import Foundation
import UWP
import WinSDK

@MainActor
enum WindowsKeptCopies {
    private static let tries = 10
    private static let pause: Duration = .milliseconds(50)

    static func put(_ package: DataPackage) -> Bool {
        guard set(package, ClipboardContentOptions()) else { return false }
        guard !keep() else { return true }
        let owner = GetClipboardOwner()
        Task {
            for _ in 0..<tries {
                try? await Task.sleep(for: pause)
                guard GetClipboardOwner() == owner, !WindowsClipboard.holdsConcealed else { return }
                if keep() { return }
            }
            QAEventLog.shared.write("copy: kept only while Yardlet runs")
        }
        return true
    }

    static func putHereOnly(_ text: String) -> Bool {
        let package = DataPackage(), options = ClipboardContentOptions()
        options.isAllowedInHistory = false
        options.isRoamable = false
        return (try? package.setText(text)) != nil && set(package, options)
    }

    private static func set(_ package: DataPackage, _ options: ClipboardContentOptions) -> Bool {
        WindowsClipboard.succeeds { (try? Clipboard.setContentWithOptions(package, options)) == true }
    }

    private static func keep() -> Bool {
        (try? Clipboard.flush()) != nil
    }
}
