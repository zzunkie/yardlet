import Foundation
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinSDK
import WinUIApplication

enum WindowsNotificationLaunch {
    private static let flag = "----AppNotificationActivated:"
    private static let tries = 10
    private static let secondsForAnotherCopy = 3
    private static let secondsForClick = 2
    private static let passed = Passed()

    static func isClick(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix(flag) }
    }

    static func register(_ manager: AppNotificationManager) throws {
        if let icon = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("Yardlet.ico"),
           FileManager.default.fileExists(atPath: icon.nativePath) {
            try manager.register("Yardlet", Uri(icon.nativePath))
        } else {
            try manager.register()
        }
    }

    static func argumentForAnotherCopy() -> String? {
        VelopackStart.run(appliesWaitingUpdate: false)
        let finished = DispatchSemaphore(value: 0), clicked = DispatchSemaphore(value: 0)
        let reader = Thread {
            _ = RoInitialize(RO_INIT_MULTITHREADED)
            if (try? XamlApplication.startWindowsAppRuntimeWithoutWindow()) != nil,
               (try? AppNotificationManager.isSupported()) == true, let manager = AppNotificationManager.default {
                _ = manager.notificationInvoked.addHandler { @Sendable _, args in
                    passed.set(args?.argument)
                    clicked.signal()
                }
                if (try? register(manager)) != nil {
                    passed.set(read())
                    if passed.argument == nil { _ = clicked.wait(timeout: .now() + .seconds(secondsForClick)) }
                    try? manager.unregister()
                }
            }
            finished.signal()
            while true { Thread.sleep(forTimeInterval: 3600) }
        }
        reader.start()
        _ = finished.wait(timeout: .now() + .seconds(secondsForAnotherCopy))
        return passed.argument
    }

    static func argument() async -> String? {
        if let argument = passed.argument { return argument }
        return await withCheckedContinuation { continuation in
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

    private final class Passed: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?

        var argument: String? { lock.withLock { stored } }

        func set(_ argument: String?) {
            lock.withLock { stored = stored ?? argument }
        }
    }
}
