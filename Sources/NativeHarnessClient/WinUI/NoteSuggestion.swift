import Foundation
import UWP
import WinUI

struct NoteSuggestionWords: Equatable {
    enum Kind: Equatable { case same, old, new }

    struct Part: Equatable {
        let words: String
        let kind: Kind
    }

    let parts: [Part]
    let summary: String
    let spoken: String

    init(_ revision: NoteRevision) {
        let all: [(String, Kind)] = [(revision.lead, .same), (revision.original, .old), (" ", .same),
                                     (revision.replacement, .new), (revision.trail, .same)]
        parts = all.filter { !$0.0.isEmpty }.map { Part(words: $0.0, kind: $0.1) }
        summary = revision.summary.isEmpty ? L10n.string("Suggested revision") : revision.summary
        spoken = L10n.format("Suggested change: %@ becomes %@", revision.original, revision.replacement)
    }
}

@MainActor
final class NoteSuggestionCard {
    let view = Grid()
    var onKeep: @MainActor () -> Void = {}
    var onReplace: @MainActor () -> Void = {}
    private let words = TextBlock()
    private let summary = ComposerParts.label("", size: Double(DesignTypeMetrics.caption), weight: 400)
    private let scroller: ScrollViewer
    private var drawn: NoteRevision?

    init() {
        words.fontSize = Double(DesignTypeMetrics.writingBody)
        words.textWrapping = .wrap
        try? AutomationProperties.setAccessibilityView(words, .raw)
        words.foreground = WindowsTheme.text.brush
        scroller = ConnectorSetupParts.scrolling(words)
        scroller.isTabStop = true
        scroller.useSystemFocusVisuals = true
        view.visibility = .collapsed
        let keep = DesignParts.button(L10n.string("Keep as is"), as: .quiet, size: .small) { [weak self] in self?.onKeep() }
        let replace = DesignParts.button(L10n.string("Replace"), as: .primary, size: .small) { [weak self] in self?.onReplace() }
        let foot = ConnectorSetupParts.ending(summary, [keep, replace])
        let stack = ConnectorSetupParts.column(spacing: 10, [scroller, foot])
        let plate = Border()
        plate.child = stack
        plate.padding = Thickness(left: 16, top: 13, right: 16, bottom: 11)
        plate.background = DesignPartColors.card.brush
        plate.borderBrush = DesignPartColors.outline.brush
        plate.borderThickness = DesignParts.even(1)
        plate.backgroundSizing = .outerBorderEdge
        plate.cornerRadius = ConversationStyle.corners(Double(DesignRadiusMetrics.surface))
        view.maxWidth = NotesLook.barWidth + 2 * NotesLook.barSide
        view.padding = DesignParts.sides(NotesLook.barSide, 8, nil, 0)
        view.children.append(plate)
    }

    func fit(height: Double) { scroller.maxHeight = NotesLook.cardHeight(in: height) }

    func show(_ revision: NoteRevision?) {
        guard revision != drawn else { return }
        drawn = revision
        words.inlines.clear()
        guard let revision else { return view.visibility = .collapsed }
        let shown = NoteSuggestionWords(revision)
        for part in shown.parts {
            let run = Run()
            run.text = part.words
            switch part.kind {
            case .same: break
            case .old:
                run.textDecorations = .strikethrough
                run.foreground = WindowsTheme.secondaryText.brush
            case .new: run.foreground = WindowsTheme.ok.brush
            }
            words.inlines.append(run)
        }
        try? AutomationProperties.setName(scroller, shown.spoken)
        summary.text = shown.summary
        try? ToolTipService.setToolTip(summary, shown.summary)
        _ = try? scroller.changeView(nil, 0, nil, true)
        view.visibility = .visible
        ScreenReader.say(shown.spoken, from: view)
    }
}
