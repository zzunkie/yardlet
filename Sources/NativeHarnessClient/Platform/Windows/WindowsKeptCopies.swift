import Foundation
import UWP
import WinSDK

@MainActor
enum WindowsKeptCopies {
    private static let tries = 10
    private static let pause: Duration = .milliseconds(50)

    static func put(_ package: DataPackage) -> Bool {
        guard (try? Clipboard.setContentWithOptions(package, ClipboardContentOptions())) == true else { return false }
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

    private static func keep() -> Bool {
        (try? Clipboard.flush()) != nil
    }
}
