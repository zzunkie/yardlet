import Foundation
import UWP
import WinUI

@MainActor
final class MailThreadToolset {
    private static let moreGlyph = "\u{E712}"

    let row: MailToolRow
    private let archive: MailTool
    private let delete: MailTool
    private let move: MailTool
    private let more: MailTool
    private let places: MailMoveFlyout
    private var flyout: MailThreadFlyout?
    private var thread: MailThread?
    private var offersSpam = false
    var print: @MainActor (WindowsMailPrint.Way) -> Void = { _ in }

    init(before: [MailWordButton], questions: MailFolderQuestions, openLink: @escaping @MainActor (URL) -> Void,
         openInNewTab: (@MainActor (MailThreadKey) -> Void)?) {
        let center = questions.center, window = questions.window, look = MailLook(isDesign: true)
        archive = MailTool(MailParts.Glyph.archive, name: L10n.string("Archive"), look: look)
        delete = MailTool(MailParts.Glyph.trash, name: L10n.string("Delete"), look: look)
        move = MailTool(MailParts.Glyph.folder, name: L10n.string("Move to…"), look: look)
        more = MailTool(Self.moreGlyph, name: L10n.string("More"), look: look)
        row = MailToolRow(before: before, tools: [archive, delete, move, more])
        places = MailMoveFlyout(center: center, window: window)
        places.changed = { [move] in move.design?.isOn = $0 }
        for (tool, change) in [(archive, MailThreadChange.archived), (delete, .trashed)] {
            tool.button.click.addHandler { _, _ in PressOnce.act { window.apply(change, in: center) } }
        }
        move.button.click.addHandler { [weak self] _, _ in
            guard let self, let thread = self.thread?.summary else { return }
            self.places.show(at: self.move.button, moving: window.origins(of: [thread], in: center), offersSpam: self.offersSpam)
        }
        let flyout = MailThreadFlyout(questions: questions, move: places, doors: .init(
            threads: { [weak self] in (self?.thread?.summary).map { [$0] } ?? [] },
            anchor: { [weak self] in self?.more.button }, openInNewTab: openInNewTab, openLink: openLink,
            print: { [weak self] in self?.print($0) }))
        self.flyout = flyout
        more.button.flyout = flyout.menu
    }

    func show(_ thread: MailThread, menu: MailThreadMenu) {
        self.thread = thread
        offersSpam = menu.reportsSpam
        archive.show(when: menu.archives)
        delete.show(when: menu.deletes)
        move.show(when: menu.moves)
        row.fit()
    }
}
