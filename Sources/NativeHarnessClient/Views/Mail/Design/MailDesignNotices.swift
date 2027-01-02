import AppKit
import SwiftUI

struct MailDesignNotices: View {
    let center: MailboxCenter
    let window: MailWindowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let toast = center.undo.toast
        VStack(spacing: 8) {
            if window.changeFailures > 0 {
                let words = L10n.counted(window.changeFailures, "%lld conversation could not be changed", "%lld conversations could not be changed")
                MailDesignToast(words: [words, window.changeFailureReason].compactMap { $0 }.joined(separator: ". "),
                                action: L10n.string("Close")) { window.changeFailures = 0 }
            }
            if let toast {
                MailDesignToast(words: toast.words, action: L10n.string("Undo")) { window.undo(in: center) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, showsReplyBar ? DesignMailMetrics.toastAboveReply : 24)
        .animation(ParityMotion.settle(reduceMotion: reduceMotion), value: toast?.id)
    }

    private var showsReplyBar: Bool { window.thread != nil && window.composition == nil && window.picks.keys.isEmpty }
}

private struct MailDesignToast: View {
    let words: String
    let action: String
    let perform: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 14) {
            Text(words).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Button(action: perform) { Text(action).fontWeight(.semibold).fixedSize().contentShape(.rect) }
                .buttonStyle(.plain)
                .parityPointer()
        }
        .font(.parity(.control, scale: scale))
        .foregroundStyle(ParityTheme.canvas)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(minHeight: DesignMailMetrics.toast * scale)
        .background(ParityTheme.text, in: RoundedRectangle(cornerRadius: DesignMailMetrics.toast * scale / 2, style: .continuous))
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityNotification.Announcement(words).post() }
    }
}

struct MailDesignKeys: NSViewRepresentable {
    let center: MailboxCenter
    let window: MailWindowState

    func makeNSView(context: Context) -> KeyView { KeyView(center: center, mail: window) }

    func updateNSView(_ view: KeyView, context: Context) {
        view.center = center
        view.mail = window
    }

    final class KeyView: NSView {
        var center: MailboxCenter
        var mail: MailWindowState
        private var monitor: Any?

        init(center: MailboxCenter, mail: MailWindowState) {
            self.center = center
            self.mail = mail
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) == true } ? nil : event
            }
        }

        func take(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor,
                  !Self.keepsKeys(window.firstResponder) else { return false }
            let key = MacShortcutEvent(event)
            if MacShortcut.mailUndo.matches(key), mail.composition == nil, center.undo.hasSomethingToUndo {
                mail.undo(in: center)
            } else if MacShortcut.mailSelectAll.matches(key), mail.composition == nil, mail.attachments.shown == nil {
                mail.pickAll(in: center)
            } else if MacShortcut.mailPrint.matches(key), mail.printable != nil {
                MailPrinting.print(mail, center)
            } else if MacShortcut.dismiss.matches(key), mail.showsFolders {
                mail.showsFolders = false
            } else if MacShortcut.dismiss.matches(key), mail.attachments.shown == nil, mail.picks.isActive {
                mail.picks.clear()
            } else {
                return false
            }
            return true
        }

        static func keepsKeys(_ responder: NSResponder?) -> Bool {
            guard let responder, !(responder is NSWindow) else { return false }
            if responder is NSTextInputClient { return !(responder is MailWebView) && !Self.isInMailPage(responder) }
            return false
        }

        private static func isInMailPage(_ responder: NSResponder) -> Bool {
            var view = responder as? NSView
            while let current = view {
                if current is MailWebView { return true }
                view = current.superview
            }
            return false
        }
    }
}
