import Foundation
import UWP
import WinUI

@MainActor
final class TaskDeleteQuestion {
    nonisolated static let choiceName = "TaskDeleteProviderCopy"

    let content = StackPanel()
    private(set) var confirmation: TaskDeleteConfirmation
    private let title = TextBlock()
    private let message = TextBlock()
    private var dialog: ContentDialog?
    private var isDressed = false

    init(_ session: SessionRecord) {
        confirmation = TaskDeleteConfirmation(session: session)
        title.fontSize = Double(DesignTypeMetrics.section)
        title.fontWeight = UWP.FontWeight(weight: 600)
        title.foreground = WindowsTheme.text.brush
        title.textWrapping = .wrap
        title.textTrimming = .characterEllipsis
        title.maxLines = 4
        WholeWords.show(confirmation.title, in: title)
        message.fontSize = Double(DesignTypeMetrics.body)
        message.foreground = WindowsTheme.secondaryText.brush
        message.textWrapping = .wrap
        WholeWords.show(confirmation.message, in: message)
        content.spacing = Double(DesignSpaceMetrics.s12)
        content.children.append(message)
        if confirmation.offersProviderCopy { content.children.append(choice()) }
    }

    func dress(_ dialog: ContentDialog, over root: XamlRoot) {
        let width = Double(DesignSidebarMetrics.deleteDialogWidth)
        content.width = ContentDialog.width(width - 2 * Double(DesignSidebarMetrics.deleteDialogPadding), over: root)
        _ = dialog.resources?.insert("ContentDialogMaxWidth", width)
        dialog.title = title
        dialog.defaultButton = .none
        for (state, look) in [("", WindowsDesignPart.State.rest), ("PointerOver", .hovered), ("Pressed", .pressed)] {
            _ = dialog.resources?.insert("ButtonBackground" + state, DesignPartColors.fill(.plain, look).brush)
            _ = dialog.resources?.insert("ButtonForeground" + state, DesignPartColors.words(.plain, look).brush)
            _ = dialog.resources?.insert("ButtonBorderBrush" + state, DesignPartColors.outline.brush)
        }
        self.dialog = dialog
        content.keyDown.addHandler { [weak self] _, args in
            guard let args, args.key == .enter, !args.handled else { return }
            args.handled = true
            if !args.keyStatus.wasKeyDown { try? self?.dialog?.hide() }
        }
        dialog.begins { [weak self] in
            guard let self, let dialog = self.dialog else { return }
            self.dressButtons(of: dialog)
            _ = try? (DialogScale.part("CloseButton", of: dialog, depth: 12) as? Button)?.focus(.programmatic)
        }
    }

    private func dressButtons(of dialog: ContentDialog) {
        guard !isDressed, let delete = DialogScale.part("PrimaryButton", of: dialog, depth: 12) as? Button,
              let cancel = DialogScale.part("CloseButton", of: dialog, depth: 12) as? Button else { return }
        isDressed = true
        for (button, part) in [(delete, WindowsDesignPart.destructive), (cancel, .plain)] {
            DesignParts.dress(button, as: part)
            DesignParts.shape(button, .regular)
            button.fontWeight = UWP.FontWeight(weight: 600)
        }
        let title = dialog.primaryButtonText, words = DesignParts.words(title)
        words.foreground = DesignPartColors.words(.destructive, .rest).brush
        delete.content = words
        try? AutomationProperties.setName(delete, title)
    }

    private func choice() -> CheckBox {
        let box = ConnectorSetupParts.check(confirmation.checkboxTitle, isOn: false) { [weak self] in self?.choose($0) }
        box.name = Self.choiceName
        box.fontSize = Double(DesignTypeMetrics.control)
        box.horizontalAlignment = .left
        return box
    }

    private func choose(_ deletesProviderCopy: Bool) {
        confirmation.deletesProviderCopy = deletesProviderCopy
        WholeWords.show(confirmation.message, in: message)
        ScreenReader.say(confirmation.message, from: message)
    }
}
