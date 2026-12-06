import AppKit
import SwiftUI

struct PersonalAgentWindowVisibility: NSViewRepresentable {
    let changed: @MainActor (Bool, UUID) -> Void

    func makeNSView(context: Context) -> ReportingView { ReportingView() }

    func updateNSView(_ view: ReportingView, context: Context) {
        view.changed = changed
        view.report()
    }

    final class ReportingView: NSView {
        var changed: (@MainActor (Bool, UUID) -> Void)?
        @MainActor static var isOnScreen: (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }
        private var observers: [NSObjectProtocol] = []
        private var reported: Bool?
        private let id = UUID()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let window {
                let update: @Sendable (Notification) -> Void = { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
                observers = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification].map {
                    NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main, using: update)
                }
            }
            report()
        }

        func report() {
            let visible = window.map { Self.isOnScreen($0) && !$0.isMiniaturized } ?? false
            guard visible != reported else { return }
            reported = visible
            DispatchQueue.main.async { [changed, id] in changed?(visible, id) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
