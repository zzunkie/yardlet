import AppKit

@MainActor
enum WindowTooltipRelease {
    static let longestHold: TimeInterval = 1.5
    static let sinceScrolling: TimeInterval = 1
    private static let namesShowSelector = NSSelectorFromString("_isToolTipCreationAndDisplayEnabled")
    private static let endSelector = NSSelectorFromString("_enableToolTipCreationAndDisplay")
    private static let startSelector = NSSelectorFromString("_disableToolTipCreationAndDisplay")
    private static var monitor: Any?
    private static var lastScroll: TimeInterval = 0
    private static weak var held: NSWindow?
    private static var heldSince: TimeInterval = 0
    private static var timer: Timer?

    static func start() {
        guard monitor == nil,
              [namesShowSelector, endSelector, startSelector].allSatisfy({ NSWindow.instancesRespond(to: $0) }) else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .scrollWheel]) { event in
            MainActor.assumeIsolated { observe(event) }
            return event
        }
    }

    static func namesShow(in window: NSWindow) -> Bool {
        guard window.responds(to: namesShowSelector) else { return true }
        typealias Read = @convention(c) (NSWindow, Selector) -> Bool
        return unsafeBitCast(window.method(for: namesShowSelector), to: Read.self)(window, namesShowSelector)
    }

    private static func observe(_ event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        if event.type == .scrollWheel {
            lastScroll = now
            return
        }
        guard let window = event.window, held !== window, !namesShow(in: window) else { return }
        held = window
        heldSince = now
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { check() }
        }
    }

    private static func check() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let window = held, window.isVisible, !namesShow(in: window) else { return stopWatching() }
        guard now - heldSince >= longestHold, now - lastScroll >= sinceScrolling else { return }
        release(window)
        stopWatching()
    }

    private static func stopWatching() {
        timer?.invalidate()
        timer = nil
        held = nil
    }

    private static func release(_ window: NSWindow) {
        for (step, undo) in [(endSelector, startSelector), (startSelector, endSelector)] {
            for _ in 0..<64 {
                _ = window.perform(step)
                if namesShow(in: window) { return }
            }
            for _ in 0..<64 { _ = window.perform(undo) }
        }
    }
}
