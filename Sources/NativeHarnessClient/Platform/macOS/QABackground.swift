import AppKit

@MainActor
enum QABackground {
    nonisolated static let isOn = ProcessInfo.processInfo.environment["YARDLET_QA_BACKGROUND"] == "1"
    private static let drawsOnScreen = CommandLine.arguments.contains { $0.hasPrefix("--ui-fixture-browser-perf=") }
        || Set(CommandLine.arguments).isSuperset(of: ["--ui-fixture=showcase", "--ui-fixture-ignore-pointer"])
    private static var observers: [any NSObjectProtocol] = []

    static func start() {
        NSApp.setActivationPolicy(.accessory)
        guard !drawsOnScreen else { return }
        DispatchQueue.main.async { NSApp.windows.forEach(moveOffScreen) }
        observers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeOcclusionStateNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { NSApp.windows.forEach(moveOffScreen) }
            }
        }
    }

    static func moveOffScreen(_ window: NSWindow) {
        guard window.sheetParent == nil else { return }
        if window.alphaValue != 0 { window.alphaValue = 0 }
        if !window.ignoresMouseEvents { window.ignoresMouseEvents = true }
        window.collectionBehavior.formUnion([.transient, .ignoresCycle])
        let screens = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        let origin = NSPoint(x: screens.minX - window.frame.width - 4000, y: screens.minY - window.frame.height - 4000)
        guard window.frame.origin != origin else { return }
        window.setFrameOrigin(origin)
    }
}
