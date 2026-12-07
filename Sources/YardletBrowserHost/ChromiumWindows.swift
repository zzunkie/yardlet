import AppKit
import Foundation

@MainActor
final class ChromiumWindows {
    struct Placement {
        var frame: CGRect?
        var above: Int?
    }

    private let send: ([String: Any]) -> Void
    private let setHidden: (Int, Bool) -> Void
    private let devTools: () -> [(tab: Int, window: NSWindow)]
    private var isShowing = false
    private var isPresenting = false
    private var devToolsFrames: [Int: CGRect] = [:]
    private var told: [String] = []
    private var observers: [any NSObjectProtocol] = []
    private var timer: Timer?
    private var shownTabs: Set<Int> = []
    private var owners: [Int: Int] = [:]
    private var placements: [Int: Placement] = [:]
    private var waitingFrom: [Int: CGRect] = [:]

    init(send: @escaping ([String: Any]) -> Void, setHidden: @escaping (Int, Bool) -> Void,
         devTools: @escaping () -> [(tab: Int, window: NSWindow)] = { [] }) {
        self.send = send
        self.setHidden = setHidden
        self.devTools = devTools
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.willCloseNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainRunLoop.perform { self?.update() }
            })
        }
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: NSApp,
                                            queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.focus() }
        })
        let timer = MainRunLoop.after(1, repeats: true) { [weak self] in self?.update() }
        timer.tolerance = 0.5
        self.timer = timer
    }

    private var seenDevTools: Set<Int> = []

    private var shown: [NSWindow] {
        let windows = NSApp.windows
        seenDevTools.formUnion(devTools().map(\.window.windowNumber))
        seenDevTools.formIntersection(windows.map(\.windowNumber))
        return windows.filter { $0.isVisible && !seenDevTools.contains($0.windowNumber) }
    }

    private var shownDevTools: [NSWindow] {
        devTools().map(\.window).filter(\.isVisible)
    }

    func showDevTools(of tab: Int, over frame: CGRect?) {
        if let frame { devToolsFrames[tab] = frame }
        guard let window = devTools().first(where: { $0.tab == tab })?.window else { return }
        let target = devToolsFrames.removeValue(forKey: tab)
        if !window.isVisible {
            if isQABackground {
                let screens = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
                window.setFrameOrigin(NSPoint(x: screens.minX - window.frame.width - 4000,
                                              y: screens.minY - window.frame.height - 4000))
                window.alphaValue = 0
            } else {
                window.setFrame(Self.devToolsFrame(of: Self.devToolsSize, over: target ?? NSScreen.main?.visibleFrame ?? window.frame),
                                display: false)
            }
            if window.title.isEmpty { window.title = Self.devToolsTitle("") }
            window.collectionBehavior.insert(.fullScreenAuxiliary)
            window.tabbingMode = .disallowed
        }
        if !isQABackground {
            NSApp.setActivationPolicy(.accessory)
            NSApp.activate()
        }
        window.makeKeyAndOrderFront(nil)
        update()
#if DEBUG
        MainRunLoop.after(3) { [weak window] in
            guard let window else { return }
            HostLog.write("devtools window tab=\(tab) title=\(window.title) visible=\(window.isVisible) size=\(window.frame.size)")
        }
#endif
    }

    static let devToolsSize = CGSize(width: 1100, height: 760)

    static func devToolsTitle(_ page: String) -> String {
        let trimmed = page.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "DevTools" }
        return trimmed.hasPrefix("DevTools") ? trimmed : "DevTools - \(trimmed)"
    }

    func setDevToolsTitle(_ title: String, of tab: Int) {
        guard let window = devTools().first(where: { $0.tab == tab })?.window else { return }
        window.title = Self.devToolsTitle(title)
#if DEBUG
        HostLog.write("devtools window tab=\(tab) title=\(window.title) visible=\(window.isVisible) size=\(window.frame.size)")
#endif
    }

    func devToolsClosed(of tab: Int) {
        devToolsFrames[tab] = nil
        MainRunLoop.perform { [weak self] in self?.update() }
    }

    static func devToolsFrame(of size: CGSize, over frame: CGRect) -> CGRect {
        var rect = CGRect(origin: .zero, size: size)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            rect.size.width = min(size.width, visible.width)
            rect.size.height = min(size.height, visible.height)
            rect.origin = NSPoint(x: frame.midX - rect.width / 2, y: frame.midY - rect.height / 2)
            rect.origin.x = min(max(rect.minX, visible.minX), visible.maxX - rect.width)
            rect.origin.y = min(max(rect.minY, visible.minY), visible.maxY - rect.height)
        }
        return rect
    }

    private let isQABackground = ProcessInfo.processInfo.environment["YARDLET_QA_BACKGROUND"] == "1"

    static func kind(of window: NSWindow) -> String {
        let className = NSStringFromClass(type(of: window))
        if className.contains("NativeWidgetMac") {
            return ["Sign in", "로그인"].contains(window.title) ? "signIn" : "passkey"
        }
        return NSApp.modalWindow != nil || className.localizedCaseInsensitiveContains("print") ? "print" : "other"
    }

    private static func isTabDialog(_ window: NSWindow) -> Bool {
        NSStringFromClass(type(of: window)).contains("NativeWidgetMac")
    }

    func opened(_ tab: Int) {
        shownTabs.insert(tab)
    }

    func closed(_ tab: Int) {
        shownTabs.remove(tab)
        let numbers = Set(owners.filter { $0.value == tab }.keys)
        for window in NSApp.windows where numbers.contains(window.windowNumber) && Self.isTabDialog(window) {
            window.close()
        }
    }

    func changeVisibility(of tab: Int, hidden: Bool) {
        let before = Set(shown.map(\.windowNumber))
        setHidden(tab, hidden)
        if hidden { shownTabs.remove(tab) } else { shownTabs.insert(tab) }
        let after = Set(shown.map(\.windowNumber))
        for number in hidden ? before.subtracting(after) : after.subtracting(before) where owners[number] != tab {
            owners[number] = tab
        }
        update()
    }

    func count(over tab: Int) -> Int {
        shown.filter { owners[$0.windowNumber] == tab }.count
    }

    private func findTabs(of windows: [NSWindow]) {
        var unknown = windows.filter { Self.isTabDialog($0) && owners[$0.windowNumber] == nil }
        guard !unknown.isEmpty else { return }
        if shownTabs.count == 1, let tab = shownTabs.first {
            for window in unknown { owners[window.windowNumber] = tab }
            return
        }
        for tab in shownTabs.sorted() where !unknown.isEmpty {
            setHidden(tab, true)
            let gone = unknown.filter { !$0.isVisible }
            setHidden(tab, false)
            for window in gone { owners[window.windowNumber] = tab }
            unknown.removeAll { window in gone.contains { $0 === window } }
        }
        for window in unknown { owners[window.windowNumber] = -1 }
#if DEBUG
        HostLog.write("Chromium windows' tabs: \(owners) (shown tabs \(shownTabs.sorted()))")
#endif
    }

    private func update() {
        let numbers = Set(NSApp.windows.map(\.windowNumber))
        owners = owners.filter { numbers.contains($0.key) }
        placements = placements.filter { numbers.contains($0.key) }
        waitingFrom = waitingFrom.filter { numbers.contains($0.key) }
        let windows = shown
        findTabs(of: windows)
        arrange(windows, raising: false)
        let showing = !windows.isEmpty
        let titles = windows.map(\.title), kinds = windows.map(Self.kind(of:))
        let ids = windows.map(\.windowNumber), tabs = windows.map { owners[$0.windowNumber] ?? -1 }
        let description = titles + kinds + ids.map(String.init) + tabs.map(String.init)
        let window: [String: Any] = showing
            ? ["isShown": true, "titles": titles, "kinds": kinds, "ids": ids, "tabs": tabs] : ["isShown": false]
        if showing, isShowing, description != told {
            told = description
            send(["chromiumWindow": window])
        }
        if showing != isShowing {
            isShowing = showing
            told = showing ? description : []
            send(["chromiumWindow": window])
        }
        let presenting = showing || !shownDevTools.isEmpty
        guard presenting != isPresenting else { return }
        isPresenting = presenting
        if isQABackground { return }
        if presenting {
            NSApp.setActivationPolicy(.accessory)
        } else {
            giveActivationBack()
            NSApp.setActivationPolicy(.prohibited)
        }
    }

    func present(_ placements: [Int: Placement]) {
        self.placements = placements
        arrange(shown, raising: true)
        guard NSApp.isActive else { return }
        if !placements.isEmpty { focus() } else if shownDevTools.isEmpty { giveActivationBack() }
    }

    private func arrange(_ windows: [NSWindow], raising: Bool) {
        let screens = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        for window in windows {
            let number = window.windowNumber
            guard let placement = placements[number] else {
                if window.frame.intersects(screens) {
                    waitingFrom[number] = window.frame
                    window.setFrameOrigin(NSPoint(x: screens.minX - window.frame.width - 4000,
                                                  y: screens.minY - window.frame.height - 4000))
                }
                window.alphaValue = 0
                window.ignoresMouseEvents = true
                continue
            }
            if !isQABackground {
                if let frame = placement.frame {
                    window.setFrameOrigin(Self.origin(of: window.frame.size, over: frame))
                } else if let earlier = waitingFrom.removeValue(forKey: number) {
                    window.setFrameOrigin(earlier.origin)
                }
                window.alphaValue = 1
                window.ignoresMouseEvents = false
            } else if window.frame.intersects(screens) {
                window.setFrameOrigin(NSPoint(x: screens.minX - window.frame.width - 4000,
                                              y: screens.minY - window.frame.height - 4000))
                window.alphaValue = 0
                window.ignoresMouseEvents = true
            }
            guard raising else { continue }
            if let above = placement.above { window.order(.above, relativeTo: above) } else { window.orderFrontRegardless() }
        }
#if DEBUG
        if raising, !placements.isEmpty {
            let placed = placements.map { "\($0.key) over \($0.value.frame.map { "\($0)" } ?? "where it is") above \($0.value.above ?? 0)" }
            HostLog.write("Chromium windows placed: \(placed.sorted().joined(separator: "; "))")
        }
#endif
    }

    static func origin(of size: CGSize, over frame: CGRect) -> NSPoint {
        var origin = NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        return origin
    }

    func close(tabs: Set<Int>?) {
        let closing = shown.filter { window in tabs.map { $0.contains(owners[window.windowNumber] ?? -1) } ?? true }
        let numbers = Set(closing.map(\.windowNumber))
        for window in closing {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let escape = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { continue }
                window.sendEvent(escape)
            }
        }
        MainRunLoop.after(0.5) {
            for window in self.shown where numbers.contains(window.windowNumber) {
                if window === NSApp.modalWindow { Self.endModal() } else { window.performClose(nil) }
            }
        }
    }

    static func endModal() {
        guard NSApp.modalWindow != nil else { return }
        HostLog.write("Yardlet Browser Host: ending the print dialog's modal session")
        NSApp.abortModal()
    }

    private func focus() {
        guard isShowing, !isQABackground,
              let window = shown.last(where: { placements[$0.windowNumber] != nil }) else { return }
        window.makeKeyAndOrderFront(nil)
    }

    private func giveActivationBack() {
        guard !isQABackground, NSApp.isActive, let yardlet = NSRunningApplication(processIdentifier: getppid()) else { return }
        yardlet.activate(from: .current, options: [])
    }
}
