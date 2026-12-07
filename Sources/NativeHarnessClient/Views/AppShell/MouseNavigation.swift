import AppKit
import SwiftUI

@MainActor
protocol MouseHistoryNavigating: NSView {}

enum MouseNavigationButton: Equatable {
    case back, forward

    init?(_ event: NSEvent) {
        switch event.buttonNumber {
        case 3: self = .back
        case 4: self = .forward
        default: return nil
        }
    }
}

struct MouseNavigationMonitor: NSViewRepresentable {
    var goBack: (() -> Void)?
    var goForward: (() -> Void)?

    func makeNSView(context: Context) -> MouseNavigationMonitorView {
        let view = MouseNavigationMonitorView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: MouseNavigationMonitorView, context: Context) {
        view.goBack = goBack
        view.goForward = goForward
    }

    static func dismantleNSView(_ view: MouseNavigationMonitorView, coordinator: ()) {
        view.stopMonitoring()
    }
}

final class MouseNavigationMonitorView: NSView {
    var goBack: (() -> Void)?
    var goForward: (() -> Void)?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, let button = MouseNavigationButton(event),
              !Self.keepsOwnHistory(at: event.locationInWindow, in: window) else { return false }
        if event.type == .otherMouseUp {
            (button == .back ? goBack : goForward)?()
        }
        return true
    }

    static func keepsOwnHistory(at point: NSPoint, in window: NSWindow) -> Bool {
        guard let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return false }
        return sequence(first: hit, next: \.superview).contains { $0 is any MouseHistoryNavigating }
    }
}

struct MiddleClickMonitor: NSViewRepresentable {
    var action: (() -> Void)?

    func makeNSView(context: Context) -> MiddleClickMonitorView {
        let view = MiddleClickMonitorView()
        view.action = action
        return view
    }

    func updateNSView(_ view: MiddleClickMonitorView, context: Context) {
        view.action = action
    }

    static func dismantleNSView(_ view: MiddleClickMonitorView, coordinator: ()) {
        view.stopMonitoring()
    }
}

final class MiddleClickMonitorView: NSView {
    var action: (() -> Void)?
    private var monitor: Any?
    private var pressedInside = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        return handle(event.type, button: event.buttonNumber, at: event.locationInWindow)
    }

    func handle(_ type: NSEvent.EventType, button: Int, at locationInWindow: NSPoint) -> Bool {
        guard button == 2, !isHiddenOrHasHiddenAncestor,
              bounds.intersection(visibleRect).contains(convert(locationInWindow, from: nil)) else {
            if type == .otherMouseUp { pressedInside = false }
            return false
        }
        if type == .otherMouseDown {
            pressedInside = true
            return true
        }
        defer { pressedInside = false }
        guard pressedInside, let action else { return pressedInside }
        action()
        return true
    }
}
