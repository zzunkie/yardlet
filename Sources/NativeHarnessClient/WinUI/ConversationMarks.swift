import Foundation
import WinUI

@MainActor
final class ConversationMarks {
    struct Page {
        let first: String
        let offset: Double
        let viewport: Double
        let isAtEnd: Bool
        let pins: Bool
    }

    let pinned = ConversationPinnedMessage()
    let rail = ConversationMarkRail()
    var element: @MainActor (String) -> ConversationTurnElement? = { _ in nil }
    var onPlaced: @MainActor () -> Void = {}
    private var feed = ConversationMarkFeed()
    private var moved: Set<String> = []
    private var looksAgain = false

    var onJump: @MainActor (ConversationMark) -> Void = { _ in } {
        didSet {
            pinned.onPress = onJump
            rail.onJump = onJump
        }
    }

    func update(rows: [ConversationTurn], hasMore: Bool) {
        feed.update(rows: rows)
        rail.show(feed.marks, hasMore: hasMore)
        if rows.isEmpty {
            moved = []
            pinned.show(nil)
        }
    }

    func follow(_ element: ConversationTurnElement) {
        element.followPlaces { [weak self] in self?.rowMoved($0) }
    }

    private func rowMoved(_ id: String) {
        moved.insert(id)
        guard !looksAgain else { return }
        looksAgain = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.looksAgain = false
            self.onPlaced()
        }
    }

    private func placeMoved() {
        guard !moved.isEmpty else { return }
        moved = moved.filter { id in
            guard let element = element(id) else { return false }
            guard let row = element.markedRow else { return true }
            feed.place(row, of: id)
            return false
        }
    }

    func read(_ page: Page) {
        placeMoved()
        feed.read(below: page.first, by: page.offset, viewport: page.viewport, atEnd: page.isAtEnd)
        pinned.show(page.pins ? feed.pinned : nil)
        rail.focus(on: feed.active)
    }
}
