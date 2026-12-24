import Foundation

struct ConversationTurnWindow: Equatable, Sendable {
    static let initialTurnCount = 10
    static let step = 10

    var turnCount: Int = Self.initialTurnCount
    var earliestTurnID: String? = nil

    func apply(to presentation: ConversationPresentation) -> ConversationPresentation {
        let turns = presentation.turns
        var start = max(0, turns.count - max(1, turnCount))
        if let earliestTurnID, let index = turns.firstIndex(where: { $0.id == earliestTurnID }) {
            start = min(start, index)
        }
        guard start > 0 else { return presentation }
        var windowed = presentation
        windowed.turns = Array(turns[start...])
        windowed.earlier = .local(hiddenCount: start)
        return windowed
    }

    func widened() -> ConversationTurnWindow {
        var window = self
        window.turnCount += Self.step
        return window
    }

    func widened(in presentation: ConversationPresentation) -> ConversationTurnWindow {
        ConversationTurnWindow(turnCount: apply(to: presentation).turns.count + Self.step)
    }

    func hides(_ turnID: String, in presentation: ConversationPresentation) -> Bool {
        presentation.turns.contains { $0.id == turnID }
            && !apply(to: presentation).turns.contains { $0.id == turnID }
    }
}

struct ConversationTurnReveal: Equatable, Sendable {
    static let cycles = 10

    struct Progress: Equatable, Sendable {
        var hidden = 0
        var earliestDrawn: String?
    }

    private(set) var boundary: String?
    private var cycle = 0

    mutating func begin(before turnID: String?) {
        self = ConversationTurnReveal(boundary: turnID)
    }

    mutating func advance(_ progress: Progress) {
        boundary = progress.earliestDrawn
        cycle = progress.hidden > 0 ? cycle + 1 : 0
    }

    mutating func end() {
        if boundary != nil { self = ConversationTurnReveal() }
    }

    func apply(to presentation: ConversationPresentation) -> (presentation: ConversationPresentation, progress: Progress) {
        guard let boundary, let arrived = presentation.turns.firstIndex(where: { $0.id == boundary }), arrived > 0
        else { return (presentation, Progress(earliestDrawn: boundary)) }
        let cyclesLeft = max(1, Self.cycles - cycle)
        let hidden = arrived - (arrived + cyclesLeft - 1) / cyclesLeft
        let earliest = presentation.turns[hidden].id
        guard hidden > 0 else { return (presentation, Progress(earliestDrawn: earliest)) }
        var drawn = presentation
        drawn.turns = Array(presentation.turns[hidden...])
        if case let .local(hiddenCount) = presentation.earlier {
            drawn.earlier = .local(hiddenCount: hiddenCount + hidden)
        } else {
            drawn.earlier = .local(hiddenCount: hidden)
        }
        return (drawn, Progress(hidden: hidden, earliestDrawn: earliest))
    }
}
