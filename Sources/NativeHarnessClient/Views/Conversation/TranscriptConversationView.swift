import SwiftUI

struct TranscriptConversationView: View {
    let harness: HarnessKind
    let transcript: TranscriptTurns
    var latestTurnIsComplete = false
    var sessionStatus: SessionStatus = .ready
    var readingPosition: TranscriptReadingPosition? = nil
    var actions = ConversationActions()
    var placement: ConversationPlacement = .panel
    var turnWindowCount = ConversationTurnWindow.initialTurnCount
    var isLoading = false
    var diagnosticID: String? = nil
    var renderState: ConversationRenderState? = nil

    var body: some View {
        ConversationTimeline(
            source: .transcript(
                transcript, harness: harness, status: sessionStatus,
                latestTurnIsComplete: latestTurnIsComplete
            ),
            placement: placement,
            readingPosition: readingPosition,
            actions: actions,
            turnWindowCount: turnWindowCount,
            isLoading: isLoading,
            diagnosticID: diagnosticID,
            renderState: renderState
        )
    }
}

extension TranscriptConversationView {
    init(
        harness: HarnessKind, entries: [TranscriptEntry], latestTurnIsComplete: Bool = false,
        sessionStatus: SessionStatus = .ready, readingPosition: TranscriptReadingPosition? = nil,
        actions: ConversationActions = ConversationActions(), placement: ConversationPlacement = .panel,
        turnWindowCount: Int = ConversationTurnWindow.initialTurnCount, isLoading: Bool = false,
        diagnosticID: String? = nil, renderState: ConversationRenderState? = nil
    ) {
        self.init(
            harness: harness, transcript: TranscriptTurns(entries), latestTurnIsComplete: latestTurnIsComplete,
            sessionStatus: sessionStatus, readingPosition: readingPosition, actions: actions, placement: placement,
            turnWindowCount: turnWindowCount, isLoading: isLoading, diagnosticID: diagnosticID,
            renderState: renderState)
    }
}
