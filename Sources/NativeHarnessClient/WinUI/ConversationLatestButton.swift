import Foundation
import UWP
import WinUI

@MainActor
final class ConversationLatestButton {
    let view = Button()
    var onPress: @MainActor () -> Void = {}
    var isShown = false {
        didSet { if isShown != oldValue { view.visibility = isShown ? .visible : .collapsed } }
    }

    init() {
        let line = ConversationStyle.row([
            ComposerParts.glyph("\u{E74B}", size: 11, color: WindowsTheme.text),
            ComposerParts.label(L10n.string("Latest response"), size: 12, color: WindowsTheme.text)
        ])
        let pill = Border()
        pill.background = WindowsTheme.elevated.brush
        pill.borderBrush = WindowsTheme.strongSeparator.brush
        pill.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        pill.cornerRadius = ConversationStyle.corners(15)
        SidebarStyle.least(30, of: pill)
        pill.padding = Thickness(left: 11, top: 0, right: 11, bottom: 0)
        pill.child = line
        view.content = pill
        ComposerParts.styleFlat(view, radius: 15)
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        view.margin = Thickness(left: 12, top: 12, right: 18, bottom: 12)
        view.horizontalAlignment = .right
        view.verticalAlignment = .bottom
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, L10n.string("Latest response"))
        HoverHint.show(L10n.string("Return to the latest response and follow new messages"), on: view)
        view.click.addHandler { [weak self] _, _ in self?.onPress() }
    }
}

@MainActor
final class ConversationPlaces {
    struct Place: Equatable {
        var turnID: String
        var offset: Double
        var share: Double?

        init(turnID: String, offset: Double, share: Double? = nil) {
            self.turnID = turnID
            self.offset = offset
            self.share = share
        }

        init?(_ bookmark: TranscriptReadingBookmark) {
            guard !bookmark.followsLatest, let id = bookmark.anchorID, bookmark.fraction.isFinite else { return nil }
            self.init(turnID: id, offset: 0, share: min(max(-1, bookmark.fraction), 1))
        }

        func bookmark(rowHeight: Double) -> TranscriptReadingBookmark? {
            guard rowHeight > 0 else { return nil }
            let share = min(max(-1, offset / rowHeight), 1)
            return TranscriptReadingBookmark(anchorID: turnID, fraction: (share * 1_000_000).rounded() / 1_000_000,
                                             followsLatest: false)
        }

        func distance(rowHeight: Double) -> Double { share.map { $0 * rowHeight } ?? offset }

        func found(in presentation: ConversationPresentation, threadID: String? = nil) -> Place? {
            if let share {
                let saved = TranscriptReadingBookmark(anchorID: turnID, fraction: share, followsLatest: false)
                return ConversationAnchorResolver(presentation: presentation, threadID: threadID).resolve(saved)
                    .flatMap { Place($0) }
            }
            if presentation.turns.contains(where: { $0.id == turnID }) { return self }
            guard let whole = ConversationTurnRows.turnID(ofPart: turnID),
                  presentation.turns.contains(where: { $0.id == whole }) else { return nil }
            return Place(turnID: whole, offset: 0)
        }
    }

    static let shared = ConversationPlaces()
    private var places: [String: Place] = [:]
    private var answers: [String: ConversationDisclosureChoices] = [:]
    private var soughtMatches: Set<String> = []
    private var shownMatches: [String: CodexHistorySearchSelection] = [:]

    func place(of conversationID: String) -> Place? { places[conversationID] }
    func keep(_ place: Place, of conversationID: String) { places[conversationID] = place }
    func forget(_ conversationID: String) { places[conversationID] = nil }

    func seekMatch(in conversationID: String) {
        forget(conversationID)
        soughtMatches.insert(conversationID)
    }

    func takesSoughtMatch(of conversationID: String) -> Bool { soughtMatches.remove(conversationID) != nil }

    func takesNewMatch(_ match: CodexHistorySearchSelection, of conversationID: String) -> Bool {
        shownMatches.updateValue(match, forKey: conversationID) != match
    }

    func answers(of conversationID: String?) -> ConversationDisclosureChoices {
        let choices = conversationID.flatMap { answers[$0] } ?? ConversationDisclosureChoices()
        if let conversationID { answers[conversationID] = choices }
        return choices
    }
}

extension TranscriptReadingPosition {
    func goOn(from other: TranscriptReadingPosition) {
        bookmark = other.bookmark
        other.bookmark = TranscriptReadingBookmark()
    }
}
