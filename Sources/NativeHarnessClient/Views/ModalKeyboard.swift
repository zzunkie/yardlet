import AppKit
import SwiftUI

// The keys every sheet and popover answers the same way: Escape goes back one step and then
// closes, the confirm key submits, the first field or list takes focus once the sheet is shown,
// and ↑ ↓ Return move through a list from anywhere in it. Each key leaves an input method's
// composition alone.

/// What the confirm key of a sheet is. A sheet with a multi-line editor leaves Return to the
/// editor for a new line and confirms with Command-Return; its single-line fields still submit
/// with Return through `onSubmit`.
enum ModalConfirmBehavior: Equatable {
    /// Return confirms (`MacShortcut.confirmDialog`): a form of single-line fields.
    case returnKey
    /// Command and the confirm key confirm: a form with a `TextEditor`.
    case commandReturn

    var binding: KeyboardShortcut? {
        guard let base = MacShortcut.confirmDialog.binding else { return nil }
        switch self {
        case .returnKey: return base
        case .commandReturn: return KeyboardShortcut(base.key, modifiers: base.modifiers.union(.command))
        }
    }
}

/// Escape in a sheet or popover, one step at a time.
enum ModalEscapeStep: Equatable {
    /// An input method is composing; the key is left to it.
    case composing
    /// The sheet is busy and cannot close yet.
    case locked
    /// The sheet went back one step (a subpage, a search's text).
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

/// A sheet's or popover's Escape. The key is a key equivalent of the sheet's window, so it works
/// wherever the focus is (or with none), as a Cancel button's does; a sheet with this scope gives
/// its Cancel button no Escape of its own.
struct ModalKeyboardScope: ViewModifier {
    var isBusy = false
    /// One step back before closing; true when it went back.
    var back: (() -> Bool)? = nil
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        content.modalShortcut(MacShortcut.dismiss.binding) {
            _ = ModalEscapeStep.run(isBusy: isBusy, back: back, dismiss: dismiss)
        }
    }
}

/// Puts the focus in a sheet's first field once the sheet's window takes the keyboard. A focus set
/// in `onAppear` is dropped while a sheet or popover is still animating in, so it is set again
/// shortly after unless something else has taken it. A focus not wanted yet (a field still
/// disabled) is set once it is.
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
                guard !Task.isCancelled else { return }
                if isUnfocused() { focus() }
            }
        }
    }
}

/// A list's keys, on the list's container rather than one field, so they still work after Tab:
/// ↑ and ↓ move the selection, Return chooses it, Space checks it in a list of checkboxes, and the
/// selection scrolls into view. A text field keeps the keys it needs (Space, and ↑ ↓ in a
/// multi-line editor), and an input method's composition keeps every key.
struct ModalListNavigation<ID: Hashable>: ViewModifier {
    let ids: [ID]
    @Binding var selection: ID?
    var proxy: ScrollViewProxy? = nil
    var choose: ((ID) -> Void)? = nil
    var toggle: ((ID) -> Void)? = nil
    /// Return in a text field chooses the selection; false leaves it to the field's own submit
    /// (a search that is sent with Return).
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
    /// A key of the sheet's window with no button of its own on screen (⌘F to the search field).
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

    /// Escape goes back with `back` (true when it did), then closes with `dismiss` unless busy.
    func modalKeyboardScope(isBusy: Bool = false, back: (() -> Bool)? = nil,
                            dismiss: @escaping () -> Void) -> some View {
        modifier(ModalKeyboardScope(isBusy: isBusy, back: back, dismiss: dismiss))
    }

    /// The confirm key of a sheet's primary button.
    func modalConfirm(_ behavior: ModalConfirmBehavior = .returnKey) -> some View {
        keyboardShortcut(behavior.binding)
    }

    /// Nil leaves the focus where the window puts it. The view keeps its identity either way.
    func modalInitialFocus(_ focus: FocusState<Bool>.Binding?) -> some View {
        modifier(ModalInitialFocus(isEnabled: focus != nil, isUnfocused: { focus.map { !$0.wrappedValue } ?? false },
                                   focus: { focus?.wrappedValue = true }))
    }

    func modalInitialFocus<Value: Hashable>(_ focus: FocusState<Value?>.Binding, _ value: Value) -> some View {
        modifier(ModalInitialFocus(isUnfocused: { focus.wrappedValue == nil }, focus: { focus.wrappedValue = value }))
    }

    func modalListNavigation<ID: Hashable>(_ ids: [ID], selection: Binding<ID?>, proxy: ScrollViewProxy? = nil,
                                           choose: ((ID) -> Void)? = nil, toggle: ((ID) -> Void)? = nil,
                                           returnInTextField: Bool = true) -> some View {
        modifier(ModalListNavigation(ids: ids, selection: selection, proxy: proxy, choose: choose,
                                     toggle: toggle, returnInTextField: returnInTextField))
    }
}
