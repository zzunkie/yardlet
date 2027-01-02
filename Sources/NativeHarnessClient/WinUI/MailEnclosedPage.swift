import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class MailEnclosedPage {
    struct Doors {
        var openLink: @MainActor (URL) -> Void
        var takeKey: @MainActor (WindowsKeyChord, Bool) -> Bool
        var windowHandle: @MainActor () -> UInt64
    }

    let view = ScrollViewer()
    private let message: MailMessage
    private let files: MailAttachmentViewer
    private let block: MailMessageBlock
    private let wheel: PageWheel
    private var page: HeldPage?
    private var isClosed = false

    init(_ enclosed: MailEnclosedMessage, files: MailAttachmentViewer, doors: Doors) {
        let message = enclosed.message, wheel = PageWheel(view)
        self.message = message
        self.files = files
        self.wheel = wheel
        block = MailMessageBlock(doors: .init(
            toggle: {}, sendDraft: {}, editDraft: {}, discardDraft: {},
            openFile: { [files] index in
                if files.items.indices.contains(index) { files.show(files.items[index]) }
            },
            saveFiles: { [files] in MailAttachmentSaving.saveAll(files.items, viewer: files, windowHandle: doors.windowHandle) },
            page: .init(openLink: doors.openLink, scroll: { wheel.turn($0) }, takeKey: doors.takeKey)))
        layOut()
        for item in files.items where MailAttachmentFiles.showsPicture(item.file) && MailAttachmentFiles.isImage(item.file) {
            files.showPicture(item)
        }
        follow()
    }

    func close() {
        isClosed = true
        block.close()
    }

    func takeKeyboard(at item: MailAttachmentViewer.Item) {
        guard let button = files.items.firstIndex(of: item).flatMap(block.fileButton) else { return KeyboardRest.take(in: view) }
        try? view.updateLayout()
        WindowKeyboard.give(.programmatic, to: button)
    }

    private func layOut() {
        let look = MailLook.current
        let subject = ConversationStyle.prose(MailText.subject(message.subject), size: look.subjectSize, semibold: true)
        WholeWords.show(MailText.subject(message.subject), in: subject)
        try? AutomationProperties.setHeadingLevel(subject, .level1)
        let column = ConnectorSetupParts.column(spacing: 14, [subject, block.view])
        column.maxWidth = look.column + 2 * look.side
        column.padding = Thickness(left: look.side, top: 16, right: look.side, bottom: 16)
        let ground = Grid()
        ground.children.append(column)
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
        view.content = ground
        KeyboardRest.prepare(view)
        page = HeldPage(view, holding: ground)
    }

    private func follow() {
        guard !isClosed else { return }
        let pictures = withObservationTracking {
            files.items.reduce(into: [String: URL]()) { pictures, item in
                if MailAttachmentFiles.showsPicture(item.file) { pictures[item.file.id] = files.url(of: item) }
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        block.show(.init(message: message, me: "", isOpen: true, canFold: false, readsFiles: true, pictures: pictures,
                         reading: WindowsMailReading(isEnclosed: true)))
    }
}
