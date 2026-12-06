import AppKit
import SwiftUI

enum ModalConfirmBehavior: Equatable {
    case returnKey
    case commandReturn

    var binding: KeyboardShortcut? {
        guard let base = MacShortcut.confirmDialog.binding else { return nil }
        switch self {
        case .returnKey: return base
        case .commandReturn: return KeyboardShortcut(base.key, modifiers: base.modifiers.union(.command))
        }
    }
}

enum ModalEscapeStep: Equatable {
    case composing
    case locked
    case back
    case dismissed

    @MainActor
    static func run(isComposing: Bool = MacShortcut.isComposingText, isBusy: Bool, back: (() -> Bool)?,
                    dismiss: () -> Void) -> Self {
        if isComposing { return .composing }
        if back?() == true { return .back }
        if isBusy { return .locked }
        dismiss()
        return .dismissed
    }
}

struct ModalKeyboardScope: ViewModifier {
    var command: MacShortcut = .dismiss
    var isBusy = false
    var back: (() -> Bool)? = nil
    let dismiss: () -> Void
    @Environment(\.imageViewerWindow) private var imageViewerWindow
    @State private var window: ObjectIdentifier?

    func body(content: Content) -> some View {
        content
            .modalShortcut(Self.yieldsEscape(imageViewerWindow: imageViewerWindow, scopeWindow: window)
                           ? nil : command.binding) {
                _ = ModalEscapeStep.run(isBusy: isBusy, back: back, dismiss: dismiss)
            }
            .background(ModalComposition())
            .background(WindowIdentityReader { window = $0 })
    }

    static func yieldsEscape(imageViewerWindow: ObjectIdentifier?, scopeWindow: ObjectIdentifier?) -> Bool {
        imageViewerWindow != nil && imageViewerWindow == scopeWindow
    }
}

struct WindowIdentityReader: NSViewRepresentable {
    let onChange: (ObjectIdentifier?) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView(onChange: onChange) }
    func updateNSView(_ nsView: ReaderView, context: Context) { nsView.onChange = onChange }

    final class ReaderView: NSView {
        var onChange: (ObjectIdentifier?) -> Void

        init(onChange: @escaping (ObjectIdentifier?) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = window.map(ObjectIdentifier.init)
            DispatchQueue.main.async { [weak self] in self?.onChange(window) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct ModalComposition: NSViewRepresentable {
    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ nsView: MonitorView, context: Context) {}
    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) { nsView.stop() }

    @MainActor static func composingView(for event: NSEvent, in window: NSWindow?) -> NSView? {
        guard event.type == .keyDown, let window, event.window === window, MacShortcut.isComposingText(in: window),
              let view = window.firstResponder as? NSView else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.contains(.command) || [36, 76].contains(event.keyCode) else { return nil }
        return view
    }

    final class MonitorView: NSView {
        private var monitor: Any?
        var isMonitoring: Bool { monitor != nil }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let view = ModalComposition.composingView(for: event, in: self?.window) else { return event }
                view.keyDown(with: event)
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension EnvironmentValues {
    @Entry var imageViewerWindow: ObjectIdentifier? = nil
}

private struct ModalInitialFocus: ViewModifier {
    var isEnabled = true
    let isUnfocused: () -> Bool
    let focus: () -> Void

    func body(content: Content) -> some View {
        content.task(id: isEnabled) {
            guard isEnabled else { return }
            focus()
            for delay in [60, 250] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, isUnfocused(),
                      !ModalInitialFocusProbe.keyboardIsElsewhere(in: NSApp.keyWindow) else { return }
                focus()
            }
        }
    }
}

enum ModalInitialFocusProbe {
    @MainActor static func keyboardIsElsewhere(in window: NSWindow?) -> Bool {
        guard let window, let responder = window.firstResponder, responder !== window else { return false }
        return responder is NSTextView || responder is NSControl
    }
}

struct ModalListNavigation<ID: Hashable>: ViewModifier {
    let ids: [ID]
    @Binding var selection: ID?
    var proxy: ScrollViewProxy? = nil
    var choose: ((ID) -> Void)? = nil
    var toggle: ((ID) -> Void)? = nil
    var returnInTextField = true

    func body(content: Content) -> some View {
        content
            .onMacKeyPress(.nextItem) { move(by: 1) }
            .onMacKeyPress(.previousItem) { move(by: -1) }
            .onMacKeyPress(.chooseItem) {
                guard let choose, let selection, ids.contains(selection),
                      returnInTextField || !MacShortcut.isEditingText else { return .ignored }
                choose(selection)
                return .handled
            }
            .onMacKeyPress(.chooseItemSpace) {
                guard let toggle, !MacShortcut.isEditingText, let selection, ids.contains(selection) else { return .ignored }
                toggle(selection)
                return .handled
            }
            .onChange(of: selection) { _, value in
                guard let value, let proxy else { return }
                proxy.scrollTo(value)
            }
    }

    private func move(by step: Int) -> KeyPress.Result {
        guard !MacShortcut.isEditingMultilineText,
              let target = ListKeyboardNavigation.target(in: ids, from: selection, by: step) else { return .ignored }
        selection = target
        return .handled
    }
}

extension View {
    func modalShortcut(_ shortcut: KeyboardShortcut?, perform: @escaping () -> Void) -> some View {
        background {
            Button("", action: perform)
                .keyboardShortcut(shortcut)
                .buttonStyle(.plain)
                .focusable(false)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    func modalKeyboardScope(_ command: MacShortcut = .dismiss, isBusy: Bool = false, back: (() -> Bool)? = nil,
                            dismiss: @escaping () -> Void) -> some View {
        modifier(ModalKeyboardScope(command: command, isBusy: isBusy, back: back, dismiss: dismiss))
    }

    func modalConfirm(_ behavior: ModalConfirmBehavior = .returnKey) -> some View {
        keyboardShortcut(behavior.binding)
    }

    func modalInitialFocus(_ focus: FocusState<Bool>.Binding?) -> some View {
        modifier(ModalInitialFocus(isEnabled: focus != nil, isUnfocused: { focus.map { !$0.wrappedValue } ?? false },
                                   focus: { focus?.wrappedValue = true }))
    }

    func modalListNavigation<ID: Hashable>(_ ids: [ID], selection: Binding<ID?>, proxy: ScrollViewProxy? = nil,
                                           choose: ((ID) -> Void)? = nil, toggle: ((ID) -> Void)? = nil,
                                           returnInTextField: Bool = true) -> some View {
        modifier(ModalListNavigation(ids: ids, selection: selection, proxy: proxy, choose: choose,
                                     toggle: toggle, returnInTextField: returnInTextField))
    }
}
