import Foundation
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinSDK

enum WindowsNotificationLaunch {
    private static let flag = "----AppNotificationActivated:"
    private static let tries = 10

    static func isClick(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix(flag) }
    }

    static func argument() async -> String? {
        await withCheckedContinuation { continuation in
            let reader = Thread {
                _ = RoInitialize(RO_INIT_MULTITHREADED)
                let argument = read()
                RoUninitialize()
                continuation.resume(returning: argument)
            }
            reader.start()
        }
    }

    private static func read() -> String? {
        for _ in 0..<tries {
            let start = try? AppInstance.getCurrent()?.getActivatedEventArgs()
            if let click = start?.data as? AppNotificationActivatedEventArgs { return click.argument }
        }
        return nil
    }
}
