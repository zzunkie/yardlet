import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class DialogLeaving {
    private struct Face {
        var title: Any?
        var content: Any?
        var primary: String
        var secondary: String
        var close: String
        var standard: ContentDialogButton
    }

    private struct Open {
        weak var leaving: DialogLeaving?
    }

    private static var open: [Open] = []
    private static var watched: [Foundation.UUID: @MainActor () -> Bool] = [:]
    static var holdsTyping: Bool {
        open.contains { $0.leaving?.hasTyped() == true } || watched.values.contains { $0() }
    }

    static func answer(of dialog: ContentDialog, hasTyped: @escaping @MainActor () -> Bool) async -> ContentDialogResult? {
        let id = Foundation.UUID()
        watched[id] = { (dialog.content as? FrameworkElement)?.isLoaded == true && hasTyped() }
        defer { watched[id] = nil }
        return try? await dialog.showAsync()?.get()
    }

    var hasTyped: @MainActor () -> Bool = { false }
    var goBack: @MainActor () -> Void = {}
    private let dialog: ContentDialog
    private var face: Face?
    private var leaves = false

    init(_ dialog: ContentDialog) {
        self.dialog = dialog
        Self.open.append(Open(leaving: self))
    }

    var isAsking: Bool { face != nil }

    func discards() -> Bool {
        guard isAsking else { return false }
        leaves = true
        return true
    }

    func finish() {
        leaves = true
        try? dialog.hide()
    }

    func mayClose() -> Bool {
        let closes = closes()
        if closes { Self.open.removeAll { $0.leaving == nil || $0.leaving === self } }
        return closes
    }

    private func closes() -> Bool {
        if leaves { return true }
        if let face {
            self.face = nil
            show(face)
            goBack()
            return false
        }
        guard hasTyped() else { return true }
        face = Face(title: dialog.title, content: dialog.content, primary: dialog.primaryButtonText,
                    secondary: dialog.secondaryButtonText, close: dialog.closeButtonText, standard: dialog.defaultButton)
        show(Face(title: L10n.string("Discard unsaved changes?"),
                  content: ConversationStyle.prose(L10n.string("What you typed here is not saved yet.")),
                  primary: L10n.string("Discard"), secondary: "", close: L10n.string("Keep Editing"), standard: .close))
        dialog.isPrimaryButtonEnabled = true
        return false
    }

    private func show(_ face: Face) {
        dialog.title = face.title
        dialog.content = face.content
        dialog.keepWordsWhole()
        dialog.primaryButtonText = face.primary
        dialog.secondaryButtonText = face.secondary
        dialog.closeButtonText = face.close
        dialog.defaultButton = face.standard
    }
}
