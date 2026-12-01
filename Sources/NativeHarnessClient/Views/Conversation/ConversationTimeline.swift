import SwiftUI

/// The record a conversation is drawn from. The renderer projects it into `ConversationPresentation`
/// and reads only that, apart from what a card still draws from its record (`source`).
enum ConversationSource {
    /// A Codex thread's typed state (`CodexConversationProjection`).
    case codex(CodexTaskState, workspaceURL: URL, historySelection: CodexHistorySearchSelection?)
    /// A shared transcript (`TranscriptConversationProjection`), in its turns.
    case transcript(
        TranscriptTurns, harness: HarnessKind, status: SessionStatus, latestTurnIsComplete: Bool,
        latestTurnWasCutOff: Bool = false
    )
    /// Turns another Mac's Yardlet sent, projected where they arrived (`RemoteConversationModel`): only
    /// the turns that changed are projected again there, so it is drawn as it is.
    case presented(ConversationPresentation)

    /// A shared transcript given as its entries.
    static func transcript(
        entries: [TranscriptEntry], harness: HarnessKind, status: SessionStatus, latestTurnIsComplete: Bool
    ) -> ConversationSource {
        .transcript(TranscriptTurns(entries), harness: harness, status: status, latestTurnIsComplete: latestTurnIsComplete)
    }
}

/// The one conversation renderer (plan A5): a scrolling column of turns with the turn rail beside
/// it, whatever record the turns come from. It plugs in once what every conversation shares (A5.2): find, following the latest output, the reading position,
/// keeping the view still while earlier turns load, and the task's actions.
///
/// It owns a `ConversationProjectionCache`, so an update projects again only the turns it changed.
///
/// Every conversation looks the same whatever its harness (D12, plan M12f): the Codex timeline's
/// spacing, bubble and rail (`ConversationLayout`). Its turns are laid out whole, in an eager stack
/// (`scrollView`), and an update draws again only the turns it changed (`ConversationTurnView` and the
/// rail compare `.equatable()`); following pins a growing conversation to its bottom.
///
/// A long turn whose work shows (it does not fold) is drawn in parts, each a row of a few runs of its
/// work (`ConversationTurnRows`), and everything below that reads turns reads rows: the window, the
/// reading position, find and the places gone to. The rail marks turns, and following reads the turns.
///
/// A conversation draws its latest 10 turns (`ConversationTurnWindow`, plan A5.3, D11); scrolling up
/// to the top brings earlier ones in, 10 at a time, once per load, as an upward infinite scroll does
/// (`TranscriptTopLoading`), and then asks a Codex thread for its earlier pages, or reads more of a
/// Claude transcript a read took from its end (`ConversationEarlierTurns.providerFile`); the rail's
/// "Load more history" asks the same way. The turns that arrive are drawn over the next few display
/// cycles the reader holds still, and the next of them each time their scrolling reaches the top, the
/// nearest first (`ConversationTurnReveal`), and as each arrives above them, the turns being read stay
/// where they are in the viewport (`TranscriptReadingTracker.placeToKeep`). Going
/// back to the latest output — a sent message, a new turn, a request to answer, "Latest response" —
/// draws the latest 10 again. Find, saved places and an opened history result read the whole loaded
/// conversation and widen the window to the turn they reach.
///
/// The source can change under the same view (plan M7): a Codex task draws its shared transcript
/// before its first turn and while detached, then its thread once the thread has turns. The scroll
/// view, following and the reading position stay; saved places and "the latest request" carry over
/// through `ConversationAnchorResolver`, which knows how a detached snapshot names a thread's turns.
struct ConversationTimeline: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let source: ConversationSource
    /// Where the conversation sits: a task's own, or inside a side panel.
    var placement: ConversationPlacement = .task
    /// The provider thread a transcript source was flattened from (a detached Codex task); a Codex
    /// source names its own.
    var snapshotThreadID: String? = nil
    var readingPosition: TranscriptReadingPosition? = nil
    /// A bookmark an earlier renderer kept for this conversation (a Codex task's shared-transcript
    /// bookmark). It is read once, when reading starts, and then cleared: from then on
    /// `readingPosition` is the conversation's one bookmark.
    var earlierReadingPosition: TranscriptReadingPosition? = nil
    var actions = ConversationActions()
    /// How many of the latest turns are drawn at first (`ConversationTurnWindow`).
    var turnWindowCount = ConversationTurnWindow.initialTurnCount
    /// The conversation is being read from the provider's own history. With no turns yet it says it
    /// is loading, not "Start a conversation": a task opened for the first time this launch, before
    /// its saved conversation arrives, is not an empty task.
    var isLoading = false
    /// Names the conversation in the blank-viewport log (`ConversationBlankViewportLog`): its task.
    var diagnosticID: String? = nil
    /// What the task keeps of its conversation between the times it is shown: its projection and its
    /// turns' hosting views (`ConversationTurnHost`). Without one the conversation keeps its own while
    /// it is shown.
    var renderState: ConversationRenderState? = nil

    @State private var ownRenderState = ConversationRenderState()
    /// Turns "Load more history" added to the window.
    @State private var addedTurnCount = 0
    /// The earliest turn the reader went to (a find match, a saved place, a history result), kept drawn.
    @State private var earliestReadTurnID: String?
    /// The reader asked the provider for its earlier turns, so every loaded turn is drawn: the page
    /// they asked for, whatever its length, and everything after it.
    @State private var drawsEveryLoadedTurn = false
    /// The earlier turns the reader brought in, drawn over the next few display cycles.
    @State private var reveal = ConversationTurnReveal()
    @State private var latestRequest = ConversationLatestRequest()
    @State private var readingTracker = TranscriptReadingTracker()
    @State private var handledInitialSearch = false
    @State private var focus = ConversationTurnFocus()
    @State private var turnFocusRequest = 0
    @State private var scrollState = TranscriptScrollFollowState()
    @State private var showsFileRewind = false
    /// The web images the person loaded in this conversation, in memory while its view is kept.
    @State private var webImages = TranscriptWebImages()
    @State private var rowListScroller = ConversationRowListScroller()
    /// Where the row list was last asked to go, and how many times it has been.
    @State private var rowTarget: ConversationRowTarget?
    /// The conversation's height, which the docked requests take a share of at most.
    @State private var conversationHeight: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.conversationFind) private var find
    /// A place in this conversation another view asked to show (a file's related task's call).
    @Environment(\.conversationPlace) private var place
    /// The task's folder, which a transcript's file changes are read against.
    @Environment(\.transcriptWorkspaceURL) private var transcriptWorkspaceURL

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.conversationTimeline)
#endif
        // The whole conversation is what find searches and saved places resolve against; the window
        // is what is drawn. Both are read in rows: a long turn whose work shows is drawn in parts
        // (`ConversationTurnRows`), each a row the window counts.
        let projected = project()
        let rows = rendering.parts.rows(of: projected)
        let whole = rows.presentation
        // What the closures below read of the whole conversation, by reference (`LoadedConversation`).
        let loaded = LoadedConversation(rows: rows, threadID: threadID)
        let window = turnWindow
        let windowed = window?.apply(to: whole) ?? whole
        let revealed = reveal.apply(to: windowed)
        let presentation = withProviderRetry(revealed.presentation)
        let turns = presentation.turns
        // What waits on the person, from the turns drawn (a request waits under its turn, Yardlet's own at the
        // latest), docked above the composer in a task's own conversation.
        let dockedRequests = docksRequests ? turns.flatMap(\.requests) : []
        // Read the latest logical turn, before splitting it into rows or applying the history window.
        let plan = placement == .task ? projected.composerPlan(hasWaitingRequest: !dockedRequests.isEmpty) : nil
        let planTurnID = plan == nil ? nil : projected.turns.last?.id
        // The turns the rows drawn are of, which the rail marks.
        let railTurns = rows.turns(drawnIn: turns)
        let hasEarlierTurns = hasEarlierTurns(presentation.earlier, firstDrawn: railTurns.first, rows: rows)
        let rowIDs = rendering.keep(turnIDs: turns.map(\.id))
        // Every turn is told the limit card that offers to continue, which can be in an earlier turn
        // than the last (notices Claude wrote after it open turns of their own). It changes only as a
        // card comes or the task moves past it, not with each entry added, so a turn is not drawn
        // again for each of them.
        let context = itemContext(presentation, dockedPlanTurnID: planTurnID)
        let latestRequestID = latestRequest.id(
            firstTurnID: whole.turns.first?.id, latestTurnID: railTurns.last?.id,
            holds: { id in loaded.whole.turns.contains { $0.id == id } },
            isRenamed: { loaded.anchors.isRenamed($0, as: $1) })
        VStack(spacing: 0) {
            Group {
                if ConversationRowListSwitch.isOn {
                    // The AppKit row list (`ConversationRowList`), in place of the stack below.
                    ConversationRowList(
                        rowIDs: rowIDs, part: loaded.rows.part(of:), row: { index in
                            let turn = turns[index]
                            return ConversationTurnHost(turn: turn, part: loaded.rows.part(of: turn.id), context: context,
                                                 handlers: handlers(for: turn, turnID: loaded.rows.turnID(of: turn.id)),
                                                 renderState: rendering)
                        },
                        renderState: rendering, scrollState: $scrollState, latestRequestID: latestRequestID,
                        pendingRequestIDs: presentation.pendingRequestIDs, readingTracker: readingTracker,
                        loadEarlier: presentation.earlier == .none ? nil : {
                            loadEarlierTurns(windowed.earlier, loadedTurnCount: loaded.whole.turns.count,
                                             before: windowed.turns.first?.id, revealing: revealed.progress, asksForMore: false)
                        },
                        earlierKey: presentation.earlier == .none ? nil : "\(presentation.earlier)|\(turns.first?.id ?? "")",
                        onReturnToLatest: returnToLatestTurns, target: rowTarget, scroller: rowListScroller
                    )
                    .environment(\.pauseTranscriptFollowing, {
                        readingTracker.cancelRestoration()
                        rowListScroller.pauseFollowing()
                    })
                    .overlay(alignment: .top) { if turns.isEmpty { emptyState } }
                    .overlay(alignment: .bottomTrailing) {
                        if scrollState.showsLatest { LatestResponseButton { rowListScroller.scrollToLatest() } }
                    }
                    .accessibilitySortPriority(placement.accessibilitySortPriority)
                    .background {
                        if let find, find.isPresented {
                            ConversationFindFeeder(find: find, source: .conversation(loaded.whole))
                        }
                    }
                    // Reading starts from the saved place, or goes on in views kept to show again
                    // (`TaskSurfaceHost`), as the stack's following does.
                    .onAppear {
                        guard !readingTracker.resumes(record: readingPosition) else { return }
                        let anchors = readingAnchors(loaded, window: window)
                        scrollState.isFollowing = readingPosition?.bookmark.followsLatest ?? true
                        readingTracker.start(record: readingPosition, itemIDs: rowIDs,
                                             startingAt: anchors.start(), resolve: anchors.resolve)
                        rowListScroller.restore(readingTracker.request)
                    }
                    .onDisappear { readingTracker.hide() }
                    .onChange(of: rowIDs) { _, ids in
                        readingTracker.updateItems(ids, resolve: readingAnchors(loaded, window: window).resolve)
                    }
                    .onChange(of: readingTracker.request) { _, request in rowListScroller.restore(request) }
                    .onChange(of: readingTracker.anchorRevision) { _, _ in rowListScroller.restore(readingTracker.request) }
                    // A match in a turn the window leaves out widens the window to it first (plan A5.2); the list
                    // goes to its row once the row is in it, and the match brings itself to the middle.
                    .onChange(of: find?.scrollRequest) { _, request in
                        guard let request else { return }
                        reveal.end()
                        readingTracker.cancelRestoration()
                        if scrollState.isFollowing { scrollState.isFollowing = false }
                        if let window, window.hides(request.scrollID, in: loaded.whole) { earliestReadTurnID = request.scrollID }
                        goTo(request.scrollID, .center)
                    }
                    .onChange(of: turnFocusRequest) { _, _ in
                        if let focusedTurnID = focus.turnID { goTo(focusedTurnID, .center) }
                    }
                    .task(id: historySelection) {
                        let restoresReading = !handledInitialSearch && readingPosition?.bookmark.followsLatest == false
                        handledInitialSearch = true
                        guard !restoresReading else { return }
                        guard historySelection != nil, let targetTurnID = Self.firstHistoryMatch(in: loaded.whole)
                        else { return }
                        reveal.end()
                        if let window, window.hides(targetTurnID, in: loaded.whole) { earliestReadTurnID = targetTurnID }
                        readingTracker.cancelRestoration()
                        scrollState.isFollowing = false
                        focus.turnID = targetTurnID
                        goTo(targetTurnID, .center, animated: true)
                    }
                    // A call another view asked for (a file's related task): the turn holding it, at its top.
                    .task(id: place?.request.id) {
                        guard placement == .task, let place else { return }
                        defer { place.done() }
                        guard let targetTurnID = Self.turn(holding: place.request.callID, in: loaded.whole) else { return }
                        reveal.end()
                        readingTracker.cancelRestoration()
                        scrollState.isFollowing = false
                        focus.turnID = targetTurnID
                        if let window, window.hides(targetTurnID, in: loaded.whole) { earliestReadTurnID = targetTurnID }
                        goTo(targetTurnID, .top)
                    }
                    .takesOfferedSize()
                } else {
                    ScrollViewReader { proxy in
                        scrollView {
                            if turns.isEmpty {
                                emptyState
                            }
                            ForEach(turns) { turn in
                                let part = loaded.rows.part(of: turn.id)
                                let host = ConversationTurnHost(
                                    turn: turn, part: part, context: context,
                                    handlers: handlers(for: turn, turnID: loaded.rows.turnID(of: turn.id)), renderState: rendering
                                ).equatable()
                                // A part goes on from the one before as the items of one turn do. Only a part
                                // takes the padding: around every turn, it cost a streaming conversation of 300
                                // turns most of half again its drawing.
                                Group {
                                    if part.continuesTurn {
                                        host.padding(.top, ConversationLayout.itemSpacing - ConversationLayout.turnSpacing)
                                    } else {
                                        host
                                    }
                                }
                                .transcriptReadingAnchor(turn.id, tracker: readingTracker)
                            }
                        }
                        .modifier(TranscriptScrollFollowing(
                            latestRequestID: latestRequestID, state: $scrollState,
                            readingPosition: readingPosition, readingTracker: readingTracker,
                            readingItemIDs: rowIDs,
                            pendingRequestIDs: presentation.pendingRequestIDs,
                            readingAnchors: readingAnchors(loaded, window: window),
                            pinsGrowthToBottom: true,
                            loadEarlier: presentation.earlier == .none ? nil : {
                                loadEarlierTurns(windowed.earlier, loadedTurnCount: loaded.whole.turns.count,
                                                 before: windowed.turns.first?.id, revealing: revealed.progress, asksForMore: false)
                            },
                            earlierKey: presentation.earlier == .none ? nil
                                : "\(presentation.earlier)|\(turns.first?.id ?? "")",
                            keepsPlaceAsEarlierItemsArrive: true,
                            diagnosticID: diagnosticID,
                            onReturnToLatest: returnToLatestTurns
                        ))
                        .accessibilitySortPriority(placement.accessibilitySortPriority)
                        .background {
                            ConversationFindScrollDriver(find: find, proxy: proxy) {
                                readingTracker.cancelRestoration()
                                if scrollState.isFollowing { scrollState.isFollowing = false }
                            }
                            if let find, find.isPresented {
                                ConversationFindFeeder(find: find, source: .conversation(loaded.whole))
                            }
                        }
                        // A match in a turn the window leaves out widens the window to it first (plan A5.2),
                        // then goes there once the turn is drawn.
                        .onChange(of: find?.scrollRequest) { _, request in
                            if request != nil { reveal.end() }
                            guard let request, let window, window.hides(request.scrollID, in: loaded.whole) else { return }
                            earliestReadTurnID = request.scrollID
                            Task { @MainActor in
                                await Task.yield()
                                guard find?.scrollRequest == request else { return }
                                proxy.scrollTo(request.scrollID, anchor: .center)
                            }
                        }
                        .onChange(of: turnFocusRequest) { _, _ in
                            guard let focusedTurnID = focus.turnID else { return }
                            proxy.scrollTo(focusedTurnID, anchor: .center)
                            // A turn the window was just widened to is laid out in the next display cycle.
                            guard earliestReadTurnID == focusedTurnID else { return }
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(30))
                                guard focus.turnID == focusedTurnID else { return }
                                proxy.scrollTo(focusedTurnID, anchor: .center)
                            }
                        }
                        .task(id: historySelection) {
                            let restoresReading = !handledInitialSearch && readingPosition?.bookmark.followsLatest == false
                            handledInitialSearch = true
                            guard !restoresReading else { return }
                            guard historySelection != nil, let targetTurnID = Self.firstHistoryMatch(in: loaded.whole)
                            else { return }
                            reveal.end()
                            // A match in a turn the window leaves out widens the window to it first.
                            if let window, window.hides(targetTurnID, in: loaded.whole) { earliestReadTurnID = targetTurnID }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            readingTracker.cancelRestoration()
                            scrollState.isFollowing = false
                            focus.turnID = targetTurnID
                            withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
                                proxy.scrollTo(targetTurnID, anchor: .center)
                            }
                        }
                        // A call another view asked for (a file's related task): the turn holding it, at its top,
                        // widening the window to it first as a history result does.
                        .task(id: place?.request.id) {
                            guard placement == .task, let place else { return }
                            defer { place.done() }
                            guard let targetTurnID = Self.turn(holding: place.request.callID, in: loaded.whole) else { return }
                            reveal.end()
                            readingTracker.cancelRestoration()
                            scrollState.isFollowing = false
                            focus.turnID = targetTurnID
                            if let window, window.hides(targetTurnID, in: loaded.whole) { earliestReadTurnID = targetTurnID }
                            // Once the widened window is drawn, and again once the place kept as its turns arrived
                            // above has settled, as find goes to a match.
                            for delay in [30, 120] {
                                try? await Task.sleep(for: .milliseconds(delay))
                                guard !Task.isCancelled else { return }
                                proxy.scrollTo(targetTurnID, anchor: .top)
                            }
                        }
                    }
                    .takesOfferedSize()
                }
            }
            // The turn rail floats over the conversation's leading gutter rather than taking width from
            // it, so the column stays centered on the composer's line. As an overlay it stays above the
            // row list's AppKit view, as the "latest" button does.
            .overlay(alignment: .leading) {
                if railTurns.count > 1 || hasEarlierTurns {
                    ConversationReadingRail(
                        marks: CodexTurnRail.marks(for: railTurns), isFollowing: scrollState.isFollowing, focus: focus, tracker: readingTracker,
                        turnID: { loaded.rows.turnID(of: $0) },
                        onFocus: { turnID in
                            readingTracker.cancelRestoration()
                            focus.turnID = turnID
                            scrollState.isFollowing = false
                            // A turn whose start the window leaves out is drawn from its start, then gone to.
                            if let window, window.hides(turnID, in: loaded.whole) { earliestReadTurnID = turnID }
                            turnFocusRequest += 1
                        },
                        hasMoreTurns: hasEarlierTurns,
                        moreTurns: "\(presentation.earlier)",
                        onLoadMore: {
                            loadEarlierTurns(windowed.earlier, loadedTurnCount: loaded.whole.turns.count,
                                             before: windowed.turns.first?.id, revealing: revealed.progress, asksForMore: true)
                        }
                    )
                    .accessibilitySortPriority(ParityAccessibility.surfacePicker - 1)
                }
            }
            // The requests the task waits on, right above its composer (`ConversationRequestDock`).
            if docksRequests, !dockedRequests.isEmpty {
                ConversationRequestDock(requests: dockedRequests, actions: actions,
                                        maximumHeight: conversationHeight * ConversationRequestDock.heightShare)
                    .clearOfFloatingPanel()
            } else if let plan, let planTurnID {
                ConversationPlanDock(plan: plan)
                    .equatable()
                    .id(planTurnID)
                    .conversationColumn()
                    .padding(.bottom, ParitySpace.s4)
                    .clearOfFloatingPanel()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { conversationHeight = $0 }
        .background {
            if placement.paintsCanvas { ParityTheme.canvas }
        }
        .environment(\.transcriptWebImages, webImages)
        .task(id: revealed.progress) { await revealArrivedTurns(revealed.progress) }
        // Shown again in kept views (`TaskSurfaceHost`), a history result is gone to as on a first show.
        .onDisappear { handledInitialSearch = false }
        .sheet(isPresented: $showsFileRewind) {
            if let rewindActions = actions.rewind { ClaudeFileRewindSheet(actions: rewindActions) }
        }
    }

    // MARK: - Projection

    private var rendering: ConversationRenderState { renderState ?? ownRenderState }

    private func project() -> ConversationPresentation {
        let cache = rendering.projection
        var presentation: ConversationPresentation
        switch source {
        case let .codex(state, workspaceURL, historySelection):
            presentation = cache.codex(state, workspaceURL: workspaceURL, historySelection: historySelection)
        case let .transcript(transcript, harness, status, latestTurnIsComplete, latestTurnWasCutOff):
            presentation = cache.transcript(
                transcript, harness: harness, status: status, latestTurnIsComplete: latestTurnIsComplete,
                latestTurnWasCutOff: latestTurnWasCutOff
            )
            // The provider's file holds turns before the ones read from it.
            if actions.readEarlierHistory != nil { presentation.earlier = .providerFile }
        case let .presented(presented):
            presentation = presented
        }
        presentation.appendHeldRequests(actions.heldRequests)
        return presentation
    }

    /// A provider retrying its response stream reads on the running turn's status line (D6): Claude
    /// Code's `api_retry`, which the task's notices carry. A Codex thread carries its own reconnects.
    private func withProviderRetry(_ presentation: ConversationPresentation) -> ConversationPresentation {
        guard let retry = actions.providerNotices?.retry, let last = presentation.turns.indices.last,
              presentation.turns[last].status == .running else { return presentation }
        var retrying = presentation
        retrying.turns[last].progress = .reconnecting(ProviderNoticeText.retry(retry))
        return retrying
    }

    /// The Codex thread the conversation is, or was flattened from.
    private var threadID: String? {
        if case let .codex(state, _, _) = source { return state.thread?.id ?? snapshotThreadID }
        return snapshotThreadID
    }

    /// Saved places read against the whole conversation. A place in a turn the window leaves out
    /// widens the window to it; the tracker keeps the place until the turn is drawn.
    private func readingAnchors(_ loaded: LoadedConversation, window: ConversationTurnWindow?) -> TranscriptReadingAnchors {
        TranscriptReadingAnchors(
            start: { [readingPosition, earlierReadingPosition, $earliestReadTurnID] in
                let anchors = loaded.anchors
                let saved = readingPosition?.bookmark ?? .init()
                let earlier = earlierReadingPosition?.bookmark
                if let earlierReadingPosition, earlier != TranscriptReadingBookmark() {
                    earlierReadingPosition.bookmark = .init()
                }
                let bookmark = anchors.startingBookmark(saved: saved, earlier: earlier)
                if !bookmark.followsLatest, let turnID = bookmark.anchorID, let window,
                   window.hides(turnID, in: loaded.whole) {
                    $earliestReadTurnID.wrappedValue = turnID
                }
                return bookmark
            },
            resolve: { loaded.anchors.resolve($0) }
        )
    }

    /// Asks the row list to bring `rowID` into view, now or once its row is in the list.
    private func goTo(_ rowID: String, _ placement: ConversationRowTarget.Placement, animated: Bool = false) {
        rowTarget = ConversationRowTarget(rowID: rowID, placement: placement, animated: animated,
                                          token: (rowTarget?.token ?? 0) + 1)
    }

    // MARK: - Turn window

    /// The window over the loaded turns: a transcript's, or the pages a Codex thread loaded.
    private var turnWindow: ConversationTurnWindow? {
        guard !drawsEveryLoadedTurn else { return nil }
        return ConversationTurnWindow(turnCount: turnWindowCount + addedTurnCount, earliestTurnID: earliestReadTurnID)
    }

    /// Turns before the ones the rows drawn are of, which the rail beside the conversation brings in:
    /// a provider's earlier turns, or turns the window leaves out. Parts of the first turn drawn that
    /// the window leaves out come in as the reader scrolls up to them.
    private func hasEarlierTurns(_ earlier: ConversationEarlierTurns, firstDrawn: ConversationTurn?,
                                 rows: ConversationTurnRows) -> Bool {
        switch earlier {
        case .none: false
        case .local: firstDrawn?.id != rows.turns.turns.first?.id
        case .provider, .providerFile: true
        }
    }

    /// The reader went back to the latest output: the window draws the latest turns again, so a
    /// conversation read far back costs no more to draw than one never scrolled.
    private func returnToLatestTurns() {
        if addedTurnCount != 0 { addedTurnCount = 0 }
        if earliestReadTurnID != nil { earliestReadTurnID = nil }
        if drawsEveryLoadedTurn { drawsEveryLoadedTurn = false }
        reveal.end()
    }

    /// Brings in the turns before the window's (`firstTurnID` is its earliest): its next step, the
    /// provider's earlier page, or more of the provider's file, whose turns the window's next step then
    /// draws. The rail's "Load more history" and scrolling up to the top both ask for them, and the
    /// turns that arrive are drawn a few each display cycle (`ConversationTurnReveal`). Turns still
    /// waiting to be drawn come first, from the earliest one drawn: reaching the top draws the next of
    /// them, and the rail asks for more, which are drawn after them.
    private func loadEarlierTurns(_ earlier: ConversationEarlierTurns, loadedTurnCount: Int, before firstTurnID: String?,
                                  revealing: ConversationTurnReveal.Progress, asksForMore: Bool) {
        let earliestDrawn = revealing.hidden > 0 ? revealing.earliestDrawn : firstTurnID
        if revealing.hidden > 0 {
            reveal.begin(before: earliestDrawn)
            guard asksForMore else { return }
        }
        switch earlier {
        case .local: addedTurnCount += ConversationTurnWindow.step
        case .provider:
            drawsEveryLoadedTurn = true
            actions.loadMoreCodexTurns()
        case .providerFile:
            addedTurnCount = max(addedTurnCount, loadedTurnCount + ConversationTurnWindow.step - turnWindowCount)
            actions.readEarlierHistory?()
        case .none: return
        }
        reveal.begin(before: earliestDrawn)
    }

    /// Draws the next of the turns that arrived once what this display cycle drew is laid out and
    /// shown, and the reader holds the view still.
    private func revealArrivedTurns(_ progress: ConversationTurnReveal.Progress) async {
        guard progress.earliestDrawn != reveal.boundary else { return }
        if progress.hidden > 0 {
            repeat {
                try? await Task.sleep(for: .seconds(1.0 / 60))
                guard !Task.isCancelled else { return }
            } while readingTracker.isReaderScrolling
        }
        reveal.advance(progress)
    }

    private var historySelection: CodexHistorySearchSelection? {
        if case let .codex(_, _, selection) = source { return selection }
        return nil
    }

    /// The turn holding the call the provider named `callID`: a Codex item, or a transcript's activity.
    static func turn(holding callID: String, in presentation: ConversationPresentation) -> String? {
        presentation.turns.first { turn in
            [turn.prompt, turn.notices, turn.work, turn.answers].contains { items in
                items.contains { item in
                    switch item.source {
                    case let .codex(codexItem, _): return codexItem.id == callID
                    case let .transcript(entry):
                        if case let .activity(activity, _) = entry.content { return activity.id == callID }
                        return false
                    }
                }
            }
        }?.id
    }

    /// The first turn holding an item the opened history result matches.
    static func firstHistoryMatch(in presentation: ConversationPresentation) -> String? {
        presentation.turns.first { turn in
            [turn.prompt, turn.notices, turn.work, turn.answers].contains { $0.contains(where: \.isHistoryMatch) }
        }?.id
    }

    // MARK: - Turns

    /// A task's own conversation docks what waits on the person above its composer, as the Claude app does;
    /// one in a side panel keeps its requests under their turns.
    private var docksRequests: Bool { placement != .panel }

    private func itemContext(_ presentation: ConversationPresentation, dockedPlanTurnID: String?) -> ConversationItemContext {
        var context = ConversationItemContext(harness: presentation.harness, workspaceURL: workspaceURL, actions: actions)
        context.docksRequests = docksRequests
        context.dockedPlanTurnID = dockedPlanTurnID
        if case let .transcript(transcript, _, _, _, _) = source {
            context.limitCardEntryID = UsageLimitContinuation.card(in: transcript.entries)?.id
        } else if let card = presentation.limitCardEntryID {
            context.limitCardEntryID = card
        } else if case let .usageLimit(_, entryID)? = presentation.turns.last?.outcome {
            // A Codex limit card is named after its turn, so the last turn's card is the latest.
            context.limitCardEntryID = entryID
        }
        return context
    }

    private var workspaceURL: URL {
        if case let .codex(_, workspaceURL, _) = source { return workspaceURL }
        return transcriptWorkspaceURL ?? URL(filePath: "/")
    }

    /// The turn's controls, offered where the turn and the task both allow them. `turn` is the row,
    /// a whole turn or a part of the turn `turnID`, whose actions say which controls it draws.
    private func handlers(for turn: ConversationTurn, turnID: String) -> ConversationTurnHandlers {
        var handlers = ConversationTurnHandlers(loadMoreItems: { actions.loadMoreCodexItems(turnID) })
        // Every harness retries by the turn's ID, the way its own app does (`AppModel.retryTurn`).
        if turn.actions.canRetry, let retry = actions.retryTurn {
            handlers.retry = { retry(turnID) }
        }
        switch source {
        case let .codex(state, _, _):
            // Codex's own turn actions act on the provider's turn.
            let codexTurn = { state.thread?.turns.first { $0.id == turnID } }
            let rewind = actions.rewind
            let restoreDraft = actions.restoreDraft
            handlers.edit = { draft in
                if let beginCodexEdit = rewind?.beginCodexEdit {
                    if let turn = codexTurn() { beginCodexEdit(turn) }
                } else {
                    restoreDraft?(draft)
                }
            }
            handlers.fork = actions.forkCodexTurn.map { fork in { fork(turnID) } }
        case .presented:
            if actions.rewind != nil { handlers.restoreFiles = { showsFileRewind = true } }
            // Another Mac's turn offers its edit and fork as that Mac's own turn does, and that Mac carries them out.
            if let edit = actions.editTurnMessage { handlers.editMessage = { target in edit(turnID, target.text) } }
            if turn.actions.canFork, let branch = actions.branch { handlers.fork = { branch(.turn(turnID)) } }
        case .transcript:
            // A transcript request goes back to the composer only where the task can take it.
            handlers.edit = actions.restoreDraft
            // The provider's own edit and file restore (Claude), and a fork of the whole
            // conversation from its latest turn (D10), in the turn menu.
            if let rewind = actions.rewind {
                handlers.editMessage = { target in rewind.beginClaudeEdit(target.text) }
                handlers.restoreFiles = { showsFileRewind = true }
            }
            if turn.actions.canFork, let branch = actions.branch {
                handlers.fork = { branch(.latest) }
            }
        }
        if let plan = turn.actions.planToImplement, let implement = actions.implementCodexPlan {
            handlers.implementPlan = { implement(plan) }
        }
        // A turn still running takes the answer into itself, as the Codex app answers from its panel.
        if !turn.actions.questionsToAnswer.isEmpty,
           let answer = turn.status.isTerminal ? actions.answerQuestion : actions.answerQuestionWhileWorking {
            handlers.answerQuestion = answer
        }
        return handlers
    }

    // MARK: - Layout

    /// The scroll view around the turns. Its content is the stack itself, never a conditional view:
    /// a scroll view whose content is a conditional view does not keep its bottom in view as the
    /// content grows past it (`defaultScrollAnchor(.bottom, for: .sizeChanges)`), which following
    /// relies on.
    ///
    /// The stack is eager: every turn the window draws is laid out, so the scroll view always knows
    /// where each one is. A lazy stack estimated the turns it had not laid out from the ones it had,
    /// and a working conversation's turns range from a line to many screens: as the running turn
    /// streamed, folded its work, took a request or a queued message, or the composer grew, the
    /// estimate moved by thousands of points, and the stack lost the turns in view — the conversation
    /// drew nothing, for up to a second or until the reader scrolled (`ConversationBlankFrameTests`).
    /// The turn window keeps what is laid out to a few screens (`ConversationTurnWindow`).
    private func scrollView<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ConversationLayout.turnSpacing, content: content)
                .scrollTargetLayout()
                .conversationColumn(alignment: .leading)
                .padding(.top, ConversationLayout.topPadding)
                .padding(.bottom, ConversationLayout.bottomPadding)
                // A drag from the margins or between turns selects, as a page's does.
                .background { ConversationPressBackdrop() }
                // The turns' frames are read in the content, which scrolling leaves as they are.
                .coordinateSpace(name: readingTracker.coordinateSpace)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(L10n.string("Loading conversation"))
                .frame(maxWidth: .infinity)
                .padding(.top, 96)
        } else {
            // A quiet line, without a symbol over it, as both apps leave an empty conversation.
            Text(L10n.string("Start a conversation"))
                .font(.system(size: 13 * interfaceScale))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 96)
        }
    }
}

/// The whole conversation as the timeline's closures read it when they run: going to a turn, find,
/// saved places, loading earlier turns. SwiftUI compares what a view's stored closures captured each
/// time the view updates, value by value, and a closure that captured the whole conversation made every
/// update compare each turn's items with the update before's, a pass over the whole history on the main
/// thread for each streamed word (a third of an update at 3,200 turns). A reference is compared by
/// identity; the closures read through one made with each update, what they captured before.
private final class LoadedConversation {
    let rows: ConversationTurnRows
    let anchors: ConversationAnchorResolver

    var whole: ConversationPresentation { rows.presentation }

    init(rows: ConversationTurnRows, threadID: String?) {
        self.rows = rows
        anchors = ConversationAnchorResolver(presentation: rows.presentation, threadID: threadID)
    }
}

/// The turn the rail marks: the one the reader went to, then the one their reading reaches. A class
/// only the rail reads (`ConversationReadingRail`), so a scroll that passes from one turn to the next
/// draws the rail again and not the timeline, which projects the conversation and compares every turn
/// it draws.
@MainActor @Observable
private final class ConversationTurnFocus {
    var turnID: String?
}

/// The rail beside the conversation with the turn being read marked. It reads the place being read
/// (`TranscriptReadingTracker.visibleAnchorID`) in a view of its own for the same reason.
private struct ConversationReadingRail: View {
    /// The turns' marks, made when the conversation's view is: a new place read makes the rail again
    /// with the same marks, which compare at once.
    let marks: [CodexTurnRail.Turn]
    let isFollowing: Bool
    let focus: ConversationTurnFocus
    let tracker: TranscriptReadingTracker
    /// The turn a row drawn is of: a long turn is drawn in parts, each a row.
    let turnID: (String) -> String
    let onFocus: (String) -> Void
    let hasMoreTurns: Bool
    let moreTurns: String
    let onLoadMore: () -> Void

    var body: some View {
        CodexTurnRail(marks: marks, focusedTurnID: isFollowing ? marks.last?.id : focus.turnID, onFocus: onFocus,
                      hasMoreTurns: hasMoreTurns, moreTurns: moreTurns, onLoadMore: onLoadMore)
            .equatable()
            .onChange(of: tracker.visibleAnchorID) { _, id in
                if !isFollowing, let id { focus.turnID = turnID(id) }
            }
    }
}

/// The conversation's column takes the size it is offered without measuring its turns, as its scroll
/// view would answer after measuring them: the window measures its smallest size on every update
/// (`NSHostingView.minSize`), asking the column for its size with no room and with all of it. Each turn
/// measured there laid its long messages out whole at widths they never show at, and again at their own. Asked its ideal size, it asks its content as before.
private struct OfferedSizeLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if let width = proposal.width, let height = proposal.height { return CGSize(width: width, height: height) }
        return subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
#if DEBUG
        MainActor.assumeIsolated { ViewBodyCensus.note(.conversationLayout) }
#endif
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    // The column has no alignment guides of its own; the default answer places the scroll view to look.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

private extension View {
    func takesOfferedSize() -> some View { OfferedSizeLayout { self } }
}

/// "The latest request", which following moves to whenever it changes: the conversation went on to a
/// new latest turn. A conversation read again under new names keeps it, so the reader is not taken to
/// the bottom when nothing new was sent: a detached Codex snapshot replaced by its thread, or what
/// Yardlet's reading cache showed replaced by the provider's own history, which holds none of the
/// turns shown before. A reader who went to an earlier turn while the history was read stays there.
/// The renderer owns one as `@State`; nothing observes it.
final class ConversationLatestRequest {
    private var turnID: String?
    /// The conversation's first turn when it was last asked.
    private var firstTurnID: String?
    private var key: String?

    /// The key for a conversation whose turns run from `firstTurnID` to `latestTurnID`. `holds(id)`
    /// says the conversation has turn `id`, and `isRenamed(old, new)` says the previous latest turn
    /// is the new one under a new name. Either is asked only when the latest turn changes.
    func id(firstTurnID: String?, latestTurnID: String?, holds: (String) -> Bool,
            isRenamed: (String, String) -> Bool) -> String? {
        let previousFirst = self.firstTurnID
        self.firstTurnID = firstTurnID
        guard latestTurnID != turnID else { return key }
        defer { turnID = latestTurnID }
        if let previous = turnID, let latestTurnID, key != nil,
           isRenamed(previous, latestTurnID) || !(holds(previous) || previousFirst.map(holds) == true) {
            return key
        }
        key = latestTurnID
        return key
    }
}
