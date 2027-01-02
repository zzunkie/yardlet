import Foundation
import UWP
import WinUI

@MainActor
final class MailThreadFlyout {
    struct Doors {
        var threads: @MainActor () -> [MailThreadSummary]
        var anchor: @MainActor () -> FrameworkElement?
        var openInNewTab: (@MainActor (MailThreadKey) -> Void)?
        var openLink: @MainActor (URL) -> Void
        var print: @MainActor (WindowsMailPrint.Way) -> Void
    }

    let menu = MenuFlyout()
    private let questions: MailFolderQuestions
    private let doors: Doors
    private let move: MailMoveFlyout
    private var moving: MailOrigins?

    private var center: MailboxCenter { questions.center }
    private var window: MailWindowState { questions.window }

    init(questions: MailFolderQuestions, move: MailMoveFlyout, doors: Doors) {
        self.questions = questions
        self.move = move
        self.doors = doors
        menu.opening.addHandler { [weak self] _, _ in self?.fill() }
        menu.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.openMove() }
        }
    }

    private func fill() {
        menu.items.clear()
        moving = nil
        let threads = doors.threads(), keys = threads.map(\.id)
        guard let first = keys.first else { return }
        let origins = window.origins(of: threads, in: center)
        let items = MailThreadMenu.items(for: threads, in: window, center, opensTabs: doors.openInNewTab != nil)
        for item in items {
            switch item {
            case .rule: menu.items.append(MenuFlyoutSeparator())
            case .move: add(item) { $0.moving = origins }
            case .forward: add(item) { $0.window.forward(first, in: $0.center) }
            case let .favorite(person, _): add(item) { $0.questions.toggleFavorite(person) }
            case .openInNewTab: add(item) { $0.doors.openInNewTab?(first) }
            case .openOriginal: add(item) { $0.openOriginal(first) }
            case let .blockPictures(sender): add(item) { $0.window.blockPictures(from: sender, in: $0.center) }
            case .print: add(item) { $0.doors.print(.paper) }
            case .savePDF: add(item) { $0.doors.print(.pdf) }
            case .notSpam, .untrash, .archive, .delete, .spam, .read, .star:
                guard let change = item.change else { continue }
                add(item) { $0.window.apply(change, to: keys, in: $0.center) }
            }
        }
        DesignMenus.dress(menu, of: .mail)
    }

    private func openOriginal(_ key: MailThreadKey) {
        questions.attempt { [center, openLink = doors.openLink] in openLink(try await center.original(of: key)) }
    }

    private func add(_ item: MailThreadMenu.Item, _ action: @escaping @MainActor (MailThreadFlyout) -> Void) {
        menu.items.append(TaskActions.item(item.title) { [weak self] in
            if let self { action(self) }
        })
    }

    private func openMove() {
        let origins = moving
        moving = nil
        guard let origins, let anchor = doors.anchor() else { return }
        move.show(at: anchor, moving: origins)
    }
}
