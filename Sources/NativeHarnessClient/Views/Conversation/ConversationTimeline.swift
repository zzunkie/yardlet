import SwiftUI

enum ConversationSource {
    case codex(CodexTaskState, workspaceURL: URL, historySelection: CodexHistorySearchSelection?)
    case transcript(
        TranscriptTurns, harness: HarnessKind, status: SessionStatus, latestTurnIsComplete: Bool,
        latestTurnWasCutOff: Bool = false
    )
    case presented(ConversationPresentation)

    static func transcript(
        entries: [TranscriptEntry], harness: HarnessKind, status: SessionStatus, latestTurnIsComplete: Bool
    ) -> ConversationSource {
        .transcript(TranscriptTurns(entries), harness: harness, status: status, latestTurnIsComplete: latestTurnIsComplete)
    }
}

struct ConversationTimeline: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let source: ConversationSource
    var placement: ConversationPlacement = .task
    var snapshotThreadID: String? = nil
    var readingPosition: TranscriptReadingPosition? = nil
    var earlierReadingPosition: TranscriptReadingPosition? = nil
    var actions = ConversationActions()
    var turnWindowCount = ConversationTurnWindow.initialTurnCount
    var isLoading = false
    var diagnosticID: String? = nil
    var renderState: ConversationRenderState? = nil

    @State private var ownRenderState = ConversationRenderState()
    @State private var addedTurnCount = 0
    @State private var earliestReadTurnID: String?
    @State private var drawsEveryLoadedTurn = false
    @State private var reveal = ConversationTurnReveal()
    @State private var latestRequest = ConversationLatestRequest()
    @State private var readingTracker = TranscriptReadingTracker()
    @State private var handledInitialSearch = false
    @State private var focus = ConversationTurnFocus()
    @State private var turnFocusRequest = 0
    @State private var scrollState = TranscriptScrollFollowState()
    @State private var showsFileRewind = false
    @State private var webImages = TranscriptWebImages()
    @State private var rowListScroller = ConversationRowListScroller()
    @State private var rowTarget: ConversationRowTarget?
    @State private var conversationHeight: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.conversationFind) private var find
    @Environment(\.conversationPlace) private var place
    @Environment(\.transcriptWorkspaceURL) private var transcriptWorkspaceURL

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.conversationTimeline)
#endif
        let projected = project()
        let rows = rendering.parts.rows(of: projected)
        let whole = rows.presentation
        let loaded = LoadedConversation(rows: rows, threadID: threadID)
        let window = turnWindow
        let windowed = window?.apply(to: whole) ?? whole
        let revealed = reveal.apply(to: windowed)
        let presentation = withProviderRetry(revealed.presentation)
        let turns = presentation.turns
        let dockedRequests = docksRequests ? turns.flatMap(\.requests) : []
        let plan = placement == .task ? projected.composerPlan(hasWaitingRequest: !dockedRequests.isEmpty) : nil
        let planTurnID = plan == nil ? nil : projected.turns.last?.id
        let railTurns = rows.turns(drawnIn: turns)
        let hasEarlierTurns = hasEarlierTurns(presentation.earlier, firstDrawn: railTurns.first, rows: rows)
        let rowIDs = rendering.keep(turnIDs: turns.map(\.id))
        let context = itemContext(presentation, dockedPlanTurnID: planTurnID)
        let latestRequestID = latestRequest.id(
            firstTurnID: whole.turns.first?.id, latestTurnID: railTurns.last?.id,
            holds: { id in loaded.whole.turns.contains { $0.id == id } },
            isRenamed: { loaded.anchors.isRenamed($0, as: $1) })
        VStack(spacing: 0) {
            Group {
                if ConversationRowListSwitch.isOn {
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
                        .task(id: place?.request.id) {
                            guard placement == .task, let place else { return }
                            defer { place.done() }
                            guard let targetTurnID = Self.turn(holding: place.request.callID, in: loaded.whole) else { return }
                            reveal.end()
                            readingTracker.cancelRestoration()
                            scrollState.isFollowing = false
                            focus.turnID = targetTurnID
                            if let window, window.hides(targetTurnID, in: loaded.whole) { earliestReadTurnID = targetTurnID }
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
            .overlay(alignment: .leading) {
                if railTurns.count > 1 || hasEarlierTurns {
                    ConversationReadingRail(
                        marks: CodexTurnRail.marks(for: railTurns), isFollowing: scrollState.isFollowing, focus: focus, tracker: readingTracker,
                        turnID: { loaded.rows.turnID(of: $0) },
                        onFocus: { turnID in
                            readingTracker.cancelRestoration()
                            focus.turnID = turnID
                            scrollState.isFollowing = false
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
        .onDisappear { handledInitialSearch = false }
        .sheet(isPresented: $showsFileRewind) {
            if let rewindActions = actions.rewind { ClaudeFileRewindSheet(actions: rewindActions) }
        }
    }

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
            if actions.readEarlierHistory != nil { presentation.earlier = .providerFile }
        case let .presented(presented):
            presentation = presented
        }
        presentation.appendHeldRequests(actions.heldRequests)
        return presentation
    }

    private func withProviderRetry(_ presentation: ConversationPresentation) -> ConversationPresentation {
        guard let retry = actions.providerNotices?.retry, let last = presentation.turns.indices.last,
              presentation.turns[last].status == .running else { return presentation }
        var retrying = presentation
        retrying.turns[last].progress = .reconnecting(ProviderNoticeText.retry(retry))
        return retrying
    }

    private var threadID: String? {
        if case let .codex(state, _, _) = source { return state.thread?.id ?? snapshotThreadID }
        return snapshotThreadID
    }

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

    private func goTo(_ rowID: String, _ placement: ConversationRowTarget.Placement, animated: Bool = false) {
        rowTarget = ConversationRowTarget(rowID: rowID, placement: placement, animated: animated,
                                          token: (rowTarget?.token ?? 0) + 1)
    }

    private var turnWindow: ConversationTurnWindow? {
        guard !drawsEveryLoadedTurn else { return nil }
        return ConversationTurnWindow(turnCount: turnWindowCount + addedTurnCount, earliestTurnID: earliestReadTurnID)
    }

    private func hasEarlierTurns(_ earlier: ConversationEarlierTurns, firstDrawn: ConversationTurn?,
                                 rows: ConversationTurnRows) -> Bool {
        switch earlier {
        case .none: false
        case .local: firstDrawn?.id != rows.turns.turns.first?.id
        case .provider, .providerFile: true
        }
    }

    private func returnToLatestTurns() {
        if addedTurnCount != 0 { addedTurnCount = 0 }
        if earliestReadTurnID != nil { earliestReadTurnID = nil }
        if drawsEveryLoadedTurn { drawsEveryLoadedTurn = false }
        reveal.end()
    }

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

    static func firstHistoryMatch(in presentation: ConversationPresentation) -> String? {
        presentation.turns.first { turn in
            [turn.prompt, turn.notices, turn.work, turn.answers].contains { $0.contains(where: \.isHistoryMatch) }
        }?.id
    }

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
            context.limitCardEntryID = entryID
        }
        return context
    }

    private var workspaceURL: URL {
        if case let .codex(_, workspaceURL, _) = source { return workspaceURL }
        return transcriptWorkspaceURL ?? URL(filePath: "/")
    }

    private func handlers(for turn: ConversationTurn, turnID: String) -> ConversationTurnHandlers {
        var handlers = ConversationTurnHandlers(loadMoreItems: { actions.loadMoreCodexItems(turnID) })
        if turn.actions.canRetry, let retry = actions.retryTurn {
            handlers.retry = { retry(turnID) }
        }
        switch source {
        case let .codex(state, _, _):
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
            if let edit = actions.editTurnMessage { handlers.editMessage = { target in edit(turnID, target.text) } }
            if turn.actions.canFork, let branch = actions.branch { handlers.fork = { branch(.turn(turnID)) } }
        case .transcript:
            handlers.edit = actions.restoreDraft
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
        if !turn.actions.questionsToAnswer.isEmpty,
           let answer = turn.status.isTerminal ? actions.answerQuestion : actions.answerQuestionWhileWorking {
            handlers.answerQuestion = answer
        }
        return handlers
    }

    private func scrollView<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ConversationScrollView {
            VStack(alignment: .leading, spacing: ConversationLayout.turnSpacing, content: content)
                .scrollTargetLayout()
                .conversationColumn(alignment: .leading)
                .padding(.top, ConversationLayout.topPadding)
                .padding(.bottom, ConversationLayout.bottomPadding)
                .background { ConversationPressBackdrop() }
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
            Text(L10n.string("Start a conversation"))
                .font(.system(size: 13 * interfaceScale))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 96)
        }
    }
}

private final class LoadedConversation {
    let rows: ConversationTurnRows
    let anchors: ConversationAnchorResolver

    var whole: ConversationPresentation { rows.presentation }

    init(rows: ConversationTurnRows, threadID: String?) {
        self.rows = rows
        anchors = ConversationAnchorResolver(presentation: rows.presentation, threadID: threadID)
    }
}

@MainActor @Observable
private final class ConversationTurnFocus {
    var turnID: String?
}

private struct ConversationReadingRail: View {
    let marks: [CodexTurnRail.Turn]
    let isFollowing: Bool
    let focus: ConversationTurnFocus
    let tracker: TranscriptReadingTracker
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

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

private extension View {
    func takesOfferedSize() -> some View { OfferedSizeLayout { self } }
}

final class ConversationLatestRequest {
    private var turnID: String?
    private var firstTurnID: String?
    private var key: String?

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
