import AppKit
import SwiftUI

private struct YardletConversationFindKey: FocusedValueKey {
    typealias Value = ConversationFindModel
}

extension FocusedValues {
    var yardletConversationFind: ConversationFindModel? {
        get { self[YardletConversationFindKey.self] }
        set { self[YardletConversationFindKey.self] = newValue }
    }
}

struct YardletConversationFindCommands: Commands {
    @FocusedValue(\.yardletConversationFind) private var find

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L10n.string("Find")) {
                if !TextFinderRouting.perform(.showFindInterface) { find?.openFromKeyWindow() }
            }
                .keyboardShortcut(MacShortcut.conversationFind.menuBinding)
                .disabled(find == nil)
            Button(L10n.string("Next result")) {
                if !TextFinderRouting.perform(.nextMatch) { find?.next() }
            }
                .keyboardShortcut(MacShortcut.nextResult.menuBinding)
                .disabled(find == nil)
            Button(L10n.string("Previous result")) {
                if !TextFinderRouting.perform(.previousMatch) { find?.previous() }
            }
                .keyboardShortcut(MacShortcut.previousResult.menuBinding)
                .disabled(find == nil)
        }
    }
}

extension ConversationFindModel {
    func openFromKeyWindow() {
        let window = NSApp.keyWindow
        let editor = window?.firstResponder as? NSTextView
        let selection = isPresented && editor?.isFieldEditor == true
            ? nil : ConversationFindSelection.text(in: editor)
        var returnFocus: (@MainActor () -> Bool)?
        if !isPresented, let bookmark = WindowFocusBookmark(window: window) {
            returnFocus = { bookmark.restore() }
        }
        open(selection: selection, returnFocus: returnFocus)
    }

    func close(fallingBackTo keyboardFocus: TaskKeyboardFocus?) {
        if !close() { keyboardFocus?.move(to: .chat) }
    }
}

enum TextFinderRouting {
    @MainActor
    static func perform(_ action: NSTextFinder.Action, in window: NSWindow? = NSApp.keyWindow) -> Bool {
        guard let text = textWithFindBar(from: window?.firstResponder) else { return false }
        let item = NSMenuItem()
        item.tag = action.rawValue
        text.performTextFinderAction(item)
        return true
    }

    @MainActor
    static func responderView(_ responder: NSResponder?) -> NSView? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let control = editor.delegate as? NSView {
            return control
        }
        return responder as? NSView
    }

    @MainActor
    static func textWithFindBar(from responder: NSResponder?) -> NSTextView? {
        guard let active = responderView(responder), !active.isHiddenOrHasHiddenAncestor else { return nil }
        if let text = active as? NSTextView, text.usesFindBar { return text }
        var view: NSView? = active
        while let current = view {
            if let scroll = current as? NSScrollView, let text = scroll.documentView as? NSTextView,
               text.usesFindBar, !text.isHiddenOrHasHiddenAncestor {
                return text
            }
            view = current.superview
        }
        return nil
    }
}

enum ConversationFindSelection {
    @MainActor
    static func text(in editor: NSTextView?) -> String? {
        let limit = 500
        if let editor {
            let range = editor.selectedRange()
            if range.location != NSNotFound, range.length > 0 {
                guard range.length <= limit, NSMaxRange(range) <= (editor.string as NSString).length else { return nil }
                return (editor.string as NSString).substring(with: range)
            }
            if editor.isFieldEditor || editor.isEditable { return nil }
        }
        guard !ConversationSelection.parts.isEmpty else { return nil }
        let text = ConversationSelection.text
        guard !text.isEmpty, (text as NSString).length <= limit else { return nil }
        return text
    }
}
