import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
enum DiscardChangesDialog {
    static func confirms(_ request: GitDiscardRequest, over owner: FrameworkElement) async -> Bool {
        let content = StackPanel()
        content.spacing = 12
        content.width = ContentDialog.width(420, over: owner.xamlRoot)
        content.children.append(ConversationStyle.text(
            request.workspaceURL.nativePath, size: ConversationStyle.captionSize, tone: .secondary))
        let files = ConversationStyle.text(request.snapshot.discardableFiles.map(\.path).joined(separator: "\n"),
                                           size: ConversationStyle.calloutSize)
        WholeWords.offerCopy(on: files)
        let scroller = ScrollViewer()
        scroller.maxHeight = 240
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = files
        content.children.append(scroller)
        content.children.append(ConversationStyle.prose(
            L10n.string("Unstaged changes in this list are discarded and its new files are deleted. This can’t be undone."),
            size: ConversationStyle.calloutSize, tone: .secondary))

        let dialog = ContentDialog()
        dialog.title = L10n.string("Discard changes")
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Discard changes")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: owner.xamlRoot)
        return (try? await dialog.showAsync()?.get()) == .primary
    }
}
