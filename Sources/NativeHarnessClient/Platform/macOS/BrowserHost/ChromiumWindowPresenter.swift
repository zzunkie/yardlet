import AppKit

@MainActor
final class ChromiumWindowPresenter {
    private final class Panel {
        weak var view: BrowserHostView?
        init(_ view: BrowserHostView) { self.view = view }
    }

    var windows: () -> [BrowserChromiumWindow] = { [] }
    var send: (BrowserHostCommand) -> Void = { _ in }
    var hostProcessID: () -> Int32? = { nil }
    private var panels: [BrowserTabID: Panel] = [:]
    private var presentation = ChromiumWindowPresentation()
    private var placed: [BrowserChromiumWindowPlacement] = []
    var placements: [BrowserChromiumWindowPlacement] { placed }
    private(set) var presentCount = 0
    private var observers: [any NSObjectProtocol] = []
    private var clickMonitor: Any?

    func panelShows(_ tab: BrowserTabID, in view: BrowserHostView) {
        panels[tab] = Panel(view)
        present()
    }

    func panelStopsShowing(_ tab: BrowserTabID, in view: BrowserHostView) {
        guard panels[tab]?.view === view || panels[tab]?.view == nil else { return }
        panels[tab] = nil
        present()
    }

    func present() {
        let windows = windows()
        let front = NSApp.orderedWindows.first { $0.isVisible && !($0 is NSPanel) }
        let placements = windows.compactMap { window -> BrowserChromiumWindowPlacement? in
            guard let tab = window.tab else { return BrowserChromiumWindowPlacement(window: window.id, above: front?.windowNumber) }
            guard let view = panels[tab]?.view, view.tabID == tab, !view.isOccluded, let panelWindow = view.window else { return nil }
            let rect = panelWindow.convertToScreen(view.convert(view.bounds, to: nil))
            return BrowserChromiumWindowPlacement(
                window: window.id, frame: BrowserRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
                above: panelWindow.windowNumber)
        }
        if !windows.isEmpty || !placed.isEmpty {
            send(.presentChromiumWindows(placements: placements))
            presentCount += 1
        }
        let before = Set(placed.map(\.window)), now = Set(placements.map(\.window))
        placed = placements
        if !now.isSubset(of: before) || (now.isEmpty && !before.isEmpty) {
            perform(presentation.windowChanged(isShown: !now.isEmpty, appIsActive: NSApp.isActive))
        }
        watch(!windows.isEmpty)
    }

    func yardletWasClicked() {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.present() } }
    }

    private func perform(_ steps: [ChromiumWindowPresentation.Step]) {
        for step in steps {
            switch step {
            case .raise:
                break
            case .handOver:
                guard !QABackground.isOn, let pid = hostProcessID() else { continue }
                NSRunningApplication(processIdentifier: pid)?.activate(from: .current, options: [])
            }
        }
    }

    private func watch(_ isOn: Bool) {
        guard isOn != !observers.isEmpty else { return }
        guard isOn else {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
            clickMonitor = nil
            return
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.present()
                self.perform(self.presentation.appCameToFront())
            }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didMoveNotification,
                     NSWindow.didResizeNotification, NSWindow.didChangeOcclusionStateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.present() }
            })
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.yardletWasClicked() }
            return event
        }
    }
}
