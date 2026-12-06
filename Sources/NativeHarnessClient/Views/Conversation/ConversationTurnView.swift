import SwiftUI

/// What a turn's controls do. The timeline makes them from the task's `ConversationActions` and the
/// turn's own `ConversationTurnActions`: a control is drawn only when the turn offers it and the task
/// can carry it out (nil).
struct ConversationTurnHandlers {
    /// Retry the turn the server was too busy for.
    var retry: (() -> Void)? = nil
    /// Put the turn's request back in the composer (its request's "Edit message", Codex), and "Edit
    /// request" on its error card while the turn's request can be edited.
    var edit: ((CodexComposerDraft) -> Void)? = nil
    /// Fork from this turn: Codex from any finished turn, Claude Code its whole conversation from its
    /// latest turn (D10).
    var fork: (() -> Void)? = nil
    /// The provider's own edit of the turn's message and restore of its files (Claude Code).
    var editMessage: ((ConversationMessageTarget) -> Void)? = nil
    var restoreFiles: (() -> Void)? = nil
    var implementPlan: (() -> Void)? = nil
    /// Sends an option of the question the turn ended on.
    var answerQuestion: ((String) -> Void)? = nil
    var loadMoreItems: () -> Void = {}
}

/// What a turn draws from the task around it, beyond the turn itself: which of its controls the task
/// can carry out, and the values its cards read from the task's actions. Only what the turn itself
/// draws: the timeline compares it for every turn on every update, and a value none of a turn's
/// cards reads drew every turn in the window again each time it changed. The task's limit state is
/// its limit card's alone (`UsageLimitCard`), and whether the task can continue changes as each
/// turn starts and ends. The warning that a limit is close, which a provider reports anew with
/// every response, is drawn above the composer (`ProviderNoticeLines`), by no turn.
struct ConversationTurnOffers: Equatable, Sendable {
    let harness: HarnessKind
    let workspaceURL: URL
    let handlers: [Bool]
    let actions: [Bool]
    /// The task's limit state, for a turn that draws a limit card.
    let drawsLimitCard: Bool
    let limitCardEntryID: UUID?
    let autoContinueResetsAt: Date?
    let canContinue: Bool
    let switchError: String?
    let docksRequests: Bool
    let hidesInlinePlan: Bool

    @MainActor
    init(turn: ConversationTurn, context: ConversationItemContext, handlers: ConversationTurnHandlers,
         drawsLimitCard: Bool) {
        harness = context.harness
        workspaceURL = context.workspaceURL
        self.handlers = [handlers.retry != nil, handlers.edit != nil, handlers.fork != nil,
                         handlers.editMessage != nil, handlers.restoreFiles != nil, handlers.implementPlan != nil,
                         handlers.answerQuestion != nil]
        let actions = context.actions
        self.actions = [actions.chooseOption != nil, actions.answer != nil, actions.showHarnessSettings != nil,
                        actions.subtaskControls != nil, actions.subtaskControls?.stop != nil,
                        actions.providerNotices != nil, actions.rewind != nil, actions.runInTerminal != nil,
                        actions.signIn != nil, actions.signIn?.moveTo != nil]
        self.drawsLimitCard = drawsLimitCard
        let billing: Bool
        if turn.actions.canRetry, case let .error(error)? = turn.outcome {
            billing = ProviderSignIn.needsSubscriptionPayment(error.message, harness: context.harness)
        } else { billing = false }
        let notices = drawsLimitCard || billing ? actions.providerNotices : nil
        limitCardEntryID = drawsLimitCard ? context.limitCardEntryID : nil
        autoContinueResetsAt = notices?.autoContinueResetsAt
        canContinue = notices?.canContinue ?? false
        switchError = notices?.switchError
        docksRequests = context.docksRequests
        hidesInlinePlan = turn.status == .running && turn.id == context.dockedPlanTurnID
    }
}

extension ConversationTurn {
    /// Whether the turn draws a plan limit's card: the limit it ended on, or one it went on past.
    var drawsLimitCard: Bool {
        if case .usageLimit = outcome { return true }
        return [prompt, notices, work, answers].contains { items in
            items.contains { if case .outcome(.usageLimit) = $0.kind { true } else { false } }
        }
    }
}

/// What a turn offers to do with its messages, drawn on the message it acts on beside that message's
/// copy and shown as the copy is, on hover or focus: the person's request offers its edit and the
/// restore of its files, the turn's answer its fork. The Claude app's Code tab (3.1623.3) and the
/// Codex app (26.1016) both put these under the message, not in a menu on the turn (2026-10-23;
/// the turn header's `…` menu is gone). The items are each provider's own: Codex
/// forks from any finished turn and puts its request back in the composer; Claude Code edits its
/// latest message, restores the files its latest message changed, and forks its whole conversation
/// from the latest turn (D10). What the turn cannot carry out now is not offered, as neither app offers
/// it.
enum ConversationTurnAction: Hashable, Sendable {
    case fork
    case editTurn
    case editMessage
    case restoreFiles
    /// Copy every message the turn said to the person (`ConversationTurn.fullResponseAnswerID`), drawn
    /// on its last one beside that message's own copy.
    case copyFullResponse

    static func items(for actions: ConversationTurnActions, handlers: ConversationTurnHandlers) -> [Self] {
        var items: [Self] = []
        if handlers.fork != nil, actions.canFork { items.append(.fork) }
        if actions.editsTurnInComposer, actions.canEdit, handlers.edit != nil { items.append(.editTurn) }
        if actions.editLatest != nil, handlers.editMessage != nil { items.append(.editMessage) }
        if actions.restoreFiles != nil, handlers.restoreFiles != nil { items.append(.restoreFiles) }
        return items
    }

    /// The answer's item, where the others are the request's.
    var isOnAnswer: Bool { self == .fork }

    /// The control the message draws for the item. Both edits read "Edit message", as the Codex app
    /// names its request's edit.
    @MainActor
    func messageAction(turn: ConversationTurn, handlers: ConversationTurnHandlers,
                       harness: HarnessKind) -> ConversationMessageAction {
        if self == .copyFullResponse {
            // Read when the person copies, not each time the turn is drawn.
            let text: @MainActor () -> String? = {
                turn.fullResponseText.map(TranscriptMarkdownDialect(messagesOf: harness).copyText)
            }
            return ConversationMessageAction(id: self, title: L10n.string("Copy full response"),
                                             systemImage: "doc.on.doc",
                                             perform: { TranscriptClipboard.copy(text()) }, copies: text)
        }
        return switch self {
        case .copyFullResponse:
            preconditionFailure("drawn above")
        case .fork:
            ConversationMessageAction(id: self, title: L10n.string("Fork from here"),
                                      systemImage: "arrow.triangle.branch") { handlers.fork?() }
        case .editTurn:
            ConversationMessageAction(id: self, title: L10n.string("Edit message"), systemImage: "pencil") {
                guard let draft = turn.actions.editDraft else { return }
                handlers.edit?(draft)
            }
        case .editMessage:
            ConversationMessageAction(id: self, title: L10n.string("Edit message"), systemImage: "pencil") {
                guard let target = turn.actions.editLatest else { return }
                handlers.editMessage?(target)
            }
        case .restoreFiles:
            ConversationMessageAction(id: self, title: L10n.string("Restore files…"),
                                      systemImage: "arrow.uturn.backward") { handlers.restoreFiles?() }
        }
    }
}

/// One turn, in the same order for every harness (plan A5.1): what was sent, the provider's notices,
/// the turn header (its work time, the fold of its work and its menu), the work (plan first, then
/// everything in the order it happened, answered requests and messages sent into the running turn
/// included), the answers, the plan question, the status line, more items, the outcome, and the
/// requests still waiting, pinned under the turn (D1). The outcome is what the turn ended on, so it
/// comes after everything the turn wrote, as the Codex app adds its turn error after the turn's items
/// and the Claude app draws a failed turn's card where the turn ended. A folded turn keeps in view
/// what the rule every harness shares keeps (`ConversationTurn.workKeptWhenFolded`): the answers it
/// went on past, the messages the person sent into it, the other messages no finished answer
/// followed, and while it runs, what came after its latest answer. A message sent into the turn that
/// stays in view parts the fold (`ConversationTurn.workStretches`), as does a message the provider said
/// to the person: the header folds the work before it, and the work after it folds on a line of its own
/// under the message, which reads the calls it folds and opens only that work.
struct ConversationTurnView: View, Equatable {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let turn: ConversationTurn
    /// The part of its turn `turn` is (`ConversationTurnRows`); a part never folds, since only a turn
    /// whose work shows is drawn in parts.
    let part: ConversationRowPart
    let context: ConversationItemContext
    let handlers: ConversationTurnHandlers
    /// What the turn draws from `context` and `handlers`, for telling an unchanged turn apart.
    private let offers: ConversationTurnOffers
    /// `turn.foldsWork`, read once: the header, the fold and every run's summary ask it, and each
    /// asking walks the turn's work.
    private let foldsWork: Bool

    init(turn: ConversationTurn, part: ConversationRowPart = .whole, context: ConversationItemContext,
         handlers: ConversationTurnHandlers, offers: ConversationTurnOffers? = nil) {
        self.turn = turn
        self.part = part
        self.context = context
        self.handlers = handlers
        self.offers = offers ?? ConversationTurnOffers(turn: turn, context: context, handlers: handlers,
                                                      drawsLimitCard: turn.drawsLimitCard)
        foldsWork = part == .whole && turn.foldsWork
    }

    /// The timeline draws each turn `.equatable()`, so an update redraws only the turns it changed
    /// rather than every turn of the conversation. Projection and row caches keep unchanged item
    /// storage. A new buffer can change the rendering, so treat it as an update without comparing
    /// its items inside SwiftUI's layout pass. Handlers are compared by what they offer.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.part == rhs.part && lhs.offers == rhs.offers && lhs.turn.isUnchanged(from: rhs.turn)
    }

    /// The live line, drawn by the part that closes the turn.
    private var live: ConversationLiveWork? {
        let stepsBefore: Int
        switch part {
        case .whole: stepsBefore = 0
        case let .tail(steps): stepsBefore = steps
        case .head, .middle: return nil
        }
        return ConversationLiveWork.make(turn, harness: context.harness, workspaceURL: context.workspaceURL,
                                         stepsBefore: stepsBefore)
    }

    /// The runs listed in the work: the live line's run is the part's that closes the turn.
    private var listedRuns: [ConversationWorkGrouping.Run] {
        part.drawsEnd ? ConversationLiveWork.listedRuns(turn) : ConversationWorkGrouping.runs(turn.work)
    }

    @State private var showsWorkDetails = false
    /// The stretches of the folded work the person opened on their own lines, by stretch.
    @State private var openedStretches: Set<String> = []
    /// What the person opened and folded in this turn, which a line or run reads when it moves
    /// between the live line and the listed work (`ConversationWorkDisclosure`).
    @State private var choices = ConversationDisclosureChoices()
    @Environment(\.conversationFind) private var find

    private func workLine(_ item: ConversationItem) -> ConversationWorkLine {
        ConversationWorkLine(item: item, harness: context.harness, workspaceURL: context.workspaceURL,
                             runInTerminal: context.actions.runInTerminal,
                             subtaskControls: context.actions.subtaskControls,
                             loadDetail: context.actions.loadLineDetail)
    }

    /// The live line, drawn anew for each run it stands for so that each starts where its rule
    /// and the person's choice for that run put it.
    private func liveLine(_ live: ConversationLiveWork) -> some View {
        let key = ConversationDisclosureChoices.runKey(live.items)
        return ConversationLiveWorkLine(
            live: live, startsOpen: ConversationWorkDisclosure.liveLineStartsOpen(live.items, choice: choices.choice(key)),
            startedAt: turn.timing.startedAt
        ) { isOpen in
            choices.record(key, isOpen: isOpen)
            // One call opens on what it holds: the line under the live line reads this choice.
            if live.items.count == 1 { choices.record(live.items[0].id, isOpen: isOpen) }
        } cell: { item in
            workLine(item)
                .equatable()
        }
        .id(key ?? "live")
    }

    var body: some View {
        let live = self.live
        VStack(alignment: .leading, spacing: ConversationLayout.itemSpacing) {
            ForEach(turn.prompt) { item in
                itemView(item)
            }

            ForEach(turn.notices) { item in
                itemView(item)
            }

            if showsHeader {
                header
            }

            if workDetailsAreVisible {
                if !offers.hidesInlinePlan, let plan = turn.plan {
                    planCard(plan)
                }

                // While the turn runs, its last run with a call still running is the live line's
                // below, not listed here as well.
                ForEach(listedRuns) { run in
                    runView(run)
                }
            } else {
                // A running turn keeps its plan in view while its work folds: it is what the turn works
                // through, as the Claude app keeps its task list open while it works.
                if !offers.hidesInlinePlan, turn.status == .running, let plan = turn.plan {
                    planCard(plan)
                }
                // What the fold keeps in view, as the Codex app keeps it out of its folded work, parted
                // at the messages in view; a running turn's live call stays the live line's.
                ForEach(ConversationWorkGrouping.stretchesWhenFolded(turn, live: live)) { stretch in
                    stretchView(stretch)
                }
            }

            ForEach(turn.answers) { item in
                itemView(item)
            }

            if let implementPlan = handlers.implementPlan {
                CodexImplementPlanPrompt(onImplement: implementPlan)
            }

            if let answered = turn.actions.answeredQuestions {
                CodexQuestionOptions(questions: answered.questions, answers: answered.answers)
            } else if turn.status.isTerminal, !turn.actions.questionsToAnswer.isEmpty {
                CodexQuestionOptions(questions: turn.actions.questionsToAnswer, onAnswer: handlers.answerQuestion)
            }

            if let live {
                // One line for the work in progress: thinking, the call that runs, or waiting on
                // the person, with the turn's steps and time.
                liveLine(live)
            } else if workDetailsAreVisible, part.drawsEnd {
                ConversationTurnStatusLine(progress: turn.progress)
            }

            if workDetailsAreVisible, turn.hasMoreItems {
                Button {
                    handlers.loadMoreItems()
                } label: {
                    Label(L10n.string("Load more items"), systemImage: "square.stack.3d.up")
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .font(.yardlet(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.accentText)
                .accessibilityHint(L10n.string("Load the next page of items for this turn."))
            }

            if let outcome = turn.outcome {
                outcomeCard(outcome)
            }

            // In a side panel the requests wait under their turn; a task's own conversation docks them
            // above its composer (`ConversationRequestDock`).
            if !context.docksRequests {
                // The composer's keys answer the oldest request a notification could answer (`ComposerApprovalKey`).
                let keyed = turn.requests.first { NotificationApprovalProjection.pendingRequest(for: $0) != nil }?.id
                ForEach(turn.requests) { request in
                    ConversationRequestCard(request: request, actions: context.actions,
                                            answeredByComposerKeys: request.id == keyed)
                }
            }

            // Questions Codex asked while it goes on working wait for the person under the turn, as the
            // Codex app keeps its question panel above its composer while the turn runs.
            if !turn.status.isTerminal, !turn.actions.questionsToAnswer.isEmpty {
                CodexQuestionOptions(questions: turn.actions.questionsToAnswer, onAnswer: handlers.answerQuestion)
            }
        }
        .environment(\.conversationDisclosureChoices, choices)
        .accessibilityElement(children: .contain)
        // Find opens the turn's work when its current match is commentary inside, as the Codex app
        // expands a turn to show a match.
        .onChange(of: find?.slot(for: .container(turn.id)).revealToken ?? 0, initial: true) { _, token in
            if token > 0 { showsWorkDetails = true }
        }
    }

    // MARK: - Items

    /// A stretch of the folded work: the message that opens it, its own fold when it hides work, then
    /// what it keeps in view, or all of its work once the person opened its fold. The first stretch has
    /// no message, and the turn header is its fold.
    @ViewBuilder
    private func stretchView(_ stretch: ConversationWorkStretch) -> some View {
        let folds = stretch.message != nil && stretch.hidesWork
        let isOpen = folds && openedStretches.contains(stretch.id)
        if let message = stretch.message {
            itemView(message)
        }
        if folds {
            let hidden = stretch.hidden
            HStack(alignment: .center, spacing: 2) {
                ConversationWorkStretchFold(title: ConversationWorkStretch.foldTitle(hiding: hidden, harness: context.harness),
                                            isOpen: isOpen) {
                    if isOpen { openedStretches.remove(stretch.id) } else { openedStretches.insert(stretch.id) }
                }
                // Folded, the line shows the images of the calls it hides at its end, as a run's summary line does.
                if !isOpen {
                    Spacer(minLength: 0)
                    ConversationToolImageThumbnails(images: hidden.flatMap(\.toolPreviewImages))
                }
            }
            // Between two messages the provider wrote, the fold sits close to both, so a line of notes
            // and the calls after it read as one step.
            .padding(.vertical, stretch.opensWithAnswer ? ConversationLayout.foldBetweenMessagesInset : 0)
        }
        ForEach(ConversationWorkGrouping.runs(isOpen ? Array(stretch.work) : stretch.kept)) { run in
            runView(run, stretchWasOpened: isOpen)
        }
    }

    /// A run of the turn's work, drawn alike in the listed work and in what a folded turn keeps in
    /// view. A run of calls folds into one summary line, while the turn runs as well; it opens when one
    /// of its calls failed, when the person opened it under the live line, and when the person opened
    /// the turn's folded work, or the stretch of it the run is in, to see it.
    @ViewBuilder
    private func runView(_ run: ConversationWorkGrouping.Run, stretchWasOpened: Bool = false) -> some View {
        switch run {
        case let .single(item):
            itemView(item)
        case let .group(items):
            let key = ConversationDisclosureChoices.runKey(items)
            ConversationWorkRun(
                lines: items.map(workLine), harness: context.harness,
                startsOpen: ConversationWorkDisclosure.groupStartsOpen(
                    items, turnIsRunning: !turn.status.isTerminal,
                    workWasOpened: foldsWork && (showsWorkDetails || stretchWasOpened),
                    choice: choices.choice(key)
                ),
                onToggle: { choices.record(key, isOpen: $0) }
            )
            .equatable()
        case let .suggestions(items):
            TaskSuggestionCard(items: items)
        }
    }

    /// An item of the turn: an answered request by the one request card, a compaction by its marker
    /// and an earlier error or limit by its turn card for every harness (B7), everything else by its
    /// item card.
    @ViewBuilder
    private func itemView(_ item: ConversationItem) -> some View {
        if item.isReadByQuestionCard {
            // Its question card draws it (`CodexQuestionOptions`).
            EmptyView()
        } else {
            itemContent(item)
        }
    }

    @ViewBuilder
    private func itemContent(_ item: ConversationItem) -> some View {
        switch item.kind {
        case let .request(request):
            ConversationRequestCard(request: request, actions: context.actions)
        case let .compaction(compaction):
            CompactionMarker(compaction: compaction)
        case let .outcome(outcome):
            outcomeCard(outcome, isTurnOutcome: false)
        default:
            ConversationItemView(item: item, isTurnFinished: turn.status.isTerminal, context: context)
                .environment(\.conversationMessageActions, messageActions(for: item))
        }
    }

    /// The turn's actions the item draws beside its copy: the person's request draws its edit and
    /// restore, the turn's last answer its fork — the request, when the turn has no answer (it failed
    /// or stopped first) — and the last message of a turn that said more than one its full copy
    /// (`ConversationTurnAction`); any other item none.
    private func messageActions(for item: ConversationItem) -> [ConversationMessageAction] {
        let answerID = turn.answers.last?.id
        let isAnswer = item.id == answerID, isRequest = item.id == requestItemID
        let copiesAll: Bool = if case .answer = item.kind { item.id == turn.fullResponseAnswerID } else { false }
        guard isAnswer || isRequest || copiesAll else { return [] }
        let items = ConversationTurnAction.items(for: turn.actions, handlers: handlers)
            .filter { $0.isOnAnswer ? isAnswer || (isRequest && answerID == nil) : isRequest }
        return ((copiesAll ? [.copyFullResponse] : []) + items)
            .map { $0.messageAction(turn: turn, handlers: handlers, harness: context.harness) }
    }

    /// The request the person sent to open the turn, which its edit and restore act on.
    private var requestItemID: String? {
        turn.prompt.first(where: \.isPersonMessage)?.id
    }

    // MARK: - Header

    /// The work summary and its fold. A finished turn reads how long it worked when its times give
    /// one — the provider's own, or its entries' (D4). A running turn reads its time on the live line
    /// instead, so its header is drawn only to fold its work, under "Work details", as is a settled
    /// turn's without a time. What the turn offers to do with its messages is on the messages
    /// (`ConversationTurnAction`).
    private var header: some View {
        let canExpand = foldsWork && turn.opensFoldedWork
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if canExpand {
                    Button {
                        showsWorkDetails.toggle()
                    } label: {
                        headerLabel(canExpand: canExpand)
                    }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .accessibilityHint(
                        workDetailsAreVisible
                            ? L10n.string("Hide work details")
                            : L10n.string("Show work details")
                    )
                } else {
                    headerLabel(canExpand: canExpand)
                }

                Spacer()
            }
            // No rule under the header: Claude Code's turns have none (2026-10-15).
        }
    }

    /// The header is drawn when it holds something: a work time or a fold (`ConversationTurn.drawsHeader`).
    private var showsHeader: Bool {
        turn.drawsHeader(foldsWork: foldsWork)
    }

    @ViewBuilder
    private func headerLabel(canExpand: Bool) -> some View {
        if turn.showsWorkTime {
            CodexWorkSummaryLabel(turn: turn, isExpanded: workDetailsAreVisible, canExpand: canExpand)
            .contentShape(Rectangle())
        } else if canExpand {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 11 * interfaceScale, weight: .medium))
                    .centeredOnCapHeight(ofTextSize: CodexWorkSummaryLabel.fontSize * interfaceScale)
                    .accessibilityHidden(true)
                Text(L10n.string("Work details"))
                    .conversationSelectionText(L10n.string("Work details"))
                DisclosureCaret(isOpen: workDetailsAreVisible, size: 8 * interfaceScale)
                    .centeredOnCapHeight(ofTextSize: CodexWorkSummaryLabel.fontSize * interfaceScale)
            }
            .font(.system(size: CodexWorkSummaryLabel.fontSize * interfaceScale))
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .contentShape(Rectangle())
        }
    }

    // MARK: - Cards

    /// A turn card for an error or a plan limit, the same for every harness (B7). The turn's own
    /// outcome offers what the turn can do about it; an earlier one the turn went on past only
    /// reports it.
    @ViewBuilder
    private func outcomeCard(_ outcome: ConversationTurnOutcome, isTurnOutcome: Bool = true) -> some View {
        switch outcome {
        case let .error(error):
            // The turn's own error offers retry while the task is idle (`ConversationTurnActions.canRetry`).
            // A transcript error also offers the harness's settings, as its row did: a missing or
            // misconfigured CLI is fixed there, and Retry alone would only fail again.
            let retry = isTurnOutcome ? handlers.retry : nil
            TranscriptErrorCard(
                harness: context.harness, title: error.title, message: error.message,
                recoverable: error.isRecoverable,
                onRetry: retry, onEditRequest: isTurnOutcome ? editFailedRequest : nil,
                onShowHarnessSettings: error.entryID == nil ? nil : context.actions.showHarnessSettings,
                signIn: isTurnOutcome ? context.actions.signIn : nil,
                providerNotices: isTurnOutcome && turn.actions.canRetry ? context.actions.providerNotices : nil
            )
        case let .usageLimit(limit, entryID):
            // Only the card the task continues from offers to continue, under another account or
            // once the limit resets (D7: a Codex limit names no reset and has no account to move to).
            UsageLimitCard(
                entryID: entryID, limit: limit, isLatest: entryID == context.limitCardEntryID,
                notices: context.actions.providerNotices
            )
        }
    }

    /// Every harness's plan is the Codex step card (M12c); text that is not steps is its one block.
    private func planCard(_ plan: ConversationPlan) -> some View {
        CodexPlanCard(plan: plan)
    }

    private var editFailedRequest: (() -> Void)? {
        guard turn.status.isTerminal, let draft = turn.actions.failedRequestDraft, let edit = handlers.edit
        else { return nil }
        return { edit(draft) }
    }

    private var workDetailsAreVisible: Bool {
        !foldsWork || showsWorkDetails
    }
}

/// The fold of the work after a message in a folded turn (`ConversationWorkStretch`), drawn as the
/// turn header draws its fold when it has no time to read, the same for every harness: a stretch has
/// no time of its own, as a Codex item carries none. It reads the calls it folds
/// (`ConversationWorkStretch.foldTitle`), or "Work details" when it folds none, and opens only the
/// work it folds, in place under it.
private struct ConversationWorkStretchFold: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String?
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        let title = title ?? L10n.string("Work details")
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 11 * interfaceScale, weight: .medium))
                    .centeredOnCapHeight(ofTextSize: CodexWorkSummaryLabel.fontSize * interfaceScale)
                    .accessibilityHidden(true)
                Text(title)
                    .conversationSelectionText(title)
                DisclosureCaret(isOpen: isOpen, size: 8 * interfaceScale)
                    .centeredOnCapHeight(ofTextSize: CodexWorkSummaryLabel.fontSize * interfaceScale)
            }
            .font(.system(size: CodexWorkSummaryLabel.fontSize * interfaceScale))
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityValue(L10n.string(isOpen ? "Expanded" : "Collapsed"))
        .accessibilityHint(isOpen ? L10n.string("Hide work details") : L10n.string("Show work details"))
    }
}

/// A run of calls folded on its summary line (`ConversationWorkGroup`), drawn again only when one of
/// its lines changed. A running turn is drawn again with each streamed fragment, and its closures are
/// made afresh each time, so without this every run of the turn worked out its summary and compared
/// its calls again for a fragment that changed none of them. Where the run starts (`startsOpen`) is
/// read only when it first appears, and `onToggle` records the person's choice under a key its calls
/// make, so neither tells two runs apart.
private struct ConversationWorkRun: View, Equatable {
    let lines: [ConversationWorkLine]
    let harness: HarnessKind
    let startsOpen: Bool
    let onToggle: (Bool) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // Every nonempty run carries the harness in each line's offers.
        lhs.lines == rhs.lines
    }

    var body: some View {
        let byID = Dictionary(lines.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        ConversationWorkGroup(items: lines.map(\.item), harness: harness, startsOpen: startsOpen, onToggle: onToggle) { item in
            if let line = byID[item.id] {
                line.equatable()
            }
        }
    }
}
