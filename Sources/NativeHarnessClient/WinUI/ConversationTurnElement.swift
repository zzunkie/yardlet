import Foundation
import UWP
import WinUI

@MainActor
struct ConversationTurnContext {
    let harness: HarnessKind
    let workspaceURL: URL?
    let card: (ConversationRequest, ConversationTurn) -> RequestCard
    var questionCard: ((ConversationTurn, [CodexAsyncQuestion], [String: ConversationQuestionAnswer]?,
                        (@MainActor (String) -> Void)?) -> CodexQuestionCard)? = nil
    let retry: (@MainActor (String) -> Void)?
    let signIn: HarnessSignIn?
    var restoreRequest: (@MainActor (CodexComposerDraft) -> Void)? = nil
    var editMessage: (@MainActor (ConversationTurn) -> Void)? = nil
    var answerQuestion: (@MainActor (String, String) -> Void)? = nil
    var answerQuestionWhileWorking: (@MainActor (String, String) -> Void)? = nil
    var notices: TaskProviderNotices? = nil
    var limitCardEntryID: UUID? = nil
}

@MainActor
final class ConversationTurnElement {
    let view = StackPanel()
    private(set) var turn: ConversationTurn
    private var context: ConversationTurnContext
    private var showsWorkDetails = false
    private var openedStretches: Set<String> = []
    private let choices = ConversationDisclosureChoices()
    private let firstObservedAt = Date()
    private var liveDetail: (text: TextBlock, steps: Int)?
    private var ticker: Task<Void, Never>?
    private var limitReset: Task<Void, Never>?
    private var signInRow: SignInRow?
    private var shownChildren: [UIElement] = []
    private var nextChildren: [UIElement] = []
    private var heldFocus: [HeldFocus] = []

    init(turn: ConversationTurn, context: ConversationTurnContext) {
        self.turn = turn
        self.context = context
        view.spacing = ConversationStyle.itemSpacing
        draw()
    }

    func update(_ turn: ConversationTurn, context: ConversationTurnContext) {
        self.turn = turn
        self.context = context
        draw()
    }

    private var lineContext: ConversationLineContext {
        ConversationLineContext(harness: context.harness, workspaceURL: context.workspaceURL, choices: choices)
    }

    private func draw() {
        nextChildren = []
        heldFocus = []
        liveDetail = nil
        limitReset?.cancel()
        limitReset = nil
        let foldsWork = turn.foldsWork
        let workShows = !foldsWork || showsWorkDetails
        let live = ConversationLiveWork.make(turn, harness: context.harness, workspaceURL: context.workspaceURL)

        for item in turn.prompt { add(item, offersEdit: true) }
        for item in turn.notices { add(item) }
        if turn.drawsHeader(foldsWork: foldsWork) { put(header(foldsWork: foldsWork)) }
        if workShows {
            if let plan = turn.plan { put(planCard(plan)) }
            for run in ConversationLiveWork.listedRuns(turn) { add(run, foldsWork: foldsWork, stretchWasOpened: false) }
        } else {
            if turn.status == .running, let plan = turn.plan { put(planCard(plan)) }
            for stretch in ConversationWorkGrouping.stretchesWhenFolded(turn, live: live) { add(stretch, foldsWork: foldsWork) }
        }
        for item in turn.answers { add(item) }
        if let answered = turn.actions.answeredQuestions, let make = context.questionCard {
            place(make(turn, answered.questions, answered.answers, nil))
        } else if turn.status.isTerminal, case let waiting = CodexQuestionSkips.shared.unskipped(turn.actions.questionsToAnswer),
                  !waiting.isEmpty, let make = context.questionCard {
            let turnID = turn.id
            var send: (@MainActor (String) -> Void)?
            if let answer = context.answerQuestion { send = { text in answer(turnID, text) } }
            place(make(turn, waiting, nil, send))
        }
        if let live {
            put(liveLine(live))
        } else if workShows, let line = statusLine(turn.progress) {
            put(line)
        }
        if let outcome = turn.outcome { put(outcomeCard(outcome, isTurnOutcome: true)) }
        if !turn.status.isTerminal, case let waiting = CodexQuestionSkips.shared.unskipped(turn.actions.questionsToAnswer),
           !waiting.isEmpty, let make = context.questionCard {
            let turnID = turn.id
            var send: (@MainActor (String) -> Void)?
            if let answer = context.answerQuestionWhileWorking { send = { text in answer(turnID, text) } }
            place(make(turn, waiting, nil, send))
        }
        view.keepChildren(nextChildren, shown: shownChildren)
        shownChildren = nextChildren
        nextChildren = []
        for held in heldFocus { held.restore() }
        heldFocus = []
        followTime()
    }

    private func put(_ element: UIElement) {
        nextChildren.append(element)
    }

    private func place(_ card: CodexQuestionCard) {
        if let held = card.heldFocus { heldFocus.append(held) }
        put(card.claimed(by: view))
    }

    private func place(_ card: RequestCard) {
        if let held = card.heldFocus { heldFocus.append(held) }
        put(card.claimed(by: view))
    }

    private func add(_ item: ConversationItem, offersEdit: Bool = false) {
        guard !item.isReadByQuestionCard else { return }
        switch item.kind {
        case let .request(request):
            place(context.card(request, turn))
        case let .outcome(outcome):
            put(outcomeCard(outcome, isTurnOutcome: false))
        case let .userMessage(text, images):
            put(ConversationMessages.sent(item, text: text, images: images,
                                                           edit: offersEdit ? editMessage : nil))
        case let .compaction(compaction):
            put(ConversationNotices.compaction(compaction))
        case let .scheduledTaskMessage(message):
            put(ConversationMessages.scheduled(message))
        case let .answer(text, isStreaming):
            put(ConversationMessages.agent(item, text: text, isCommentary: false,
                                                            isStreaming: isStreaming, harness: context.harness))
        case let .commentary(text, isStreaming):
            put(ConversationMessages.agent(item, text: text, isCommentary: true,
                                                            isStreaming: isStreaming, harness: context.harness))
        case let .proposedPlan(text, _):
            put(MarkdownView.element(text, dialect: TranscriptMarkdownDialect(messagesOf: context.harness)))
        default:
            if let line = ConversationWorkLines.line(for: item, context: lineContext) { put(line) }
        }
    }

    private func add(_ run: ConversationWorkGrouping.Run, foldsWork: Bool, stretchWasOpened: Bool) {
        switch run {
        case let .single(item):
            add(item)
        case let .group(items):
            let key = ConversationDisclosureChoices.runKey(items)
            let choices = self.choices
            let startsOpen = ConversationWorkDisclosure.groupStartsOpen(
                items, turnIsRunning: !turn.status.isTerminal,
                workWasOpened: foldsWork && (showsWorkDetails || stretchWasOpened), choice: choices.choice(key)
            )
            put(ConversationWorkLines.group(items, context: lineContext, startsOpen: startsOpen) { open in
                choices.record(key, isOpen: open)
            })
        case .suggestions:
            break
        }
    }

    private func add(_ stretch: ConversationWorkStretch, foldsWork: Bool) {
        let folds = stretch.message != nil && stretch.hidesWork
        let isOpen = folds && openedStretches.contains(stretch.id)
        if let message = stretch.message { add(message) }
        if folds {
            let id = stretch.id
            let fold = workDetailsFold(title: stretch.foldTitle(harness: context.harness), isOpen: isOpen) { [weak self] open in
                guard let self else { return }
                if open { self.openedStretches.insert(id) } else { self.openedStretches.remove(id) }
                self.draw()
            }
            if stretch.opensWithAnswer {
                let inset = -ConversationStyle.itemSpacing / 2
                fold.margin = Thickness(left: 0, top: inset, right: 0, bottom: inset)
            }
            put(fold)
        }
        for run in ConversationWorkGrouping.runs(isOpen ? Array(stretch.work) : stretch.kept) {
            add(run, foldsWork: foldsWork, stretchWasOpened: isOpen)
        }
    }

    private func header(foldsWork: Bool) -> UIElement {
        let canExpand = foldsWork && turn.opensFoldedWork
        let isOpen = showsWorkDetails
        guard turn.showsWorkTime else {
            return workDetailsFold(isOpen: isOpen) { [weak self] open in self?.showWork(open) }
        }
        let title = ConversationStyle.text(turn.workTimeTitle, size: ConversationStyle.captionSize, tone: .secondary,
                                           selectable: false, wraps: false)
        title.verticalAlignment = .center
        guard canExpand else {
            title.margin = Thickness(left: 2, top: 0, right: 2, bottom: 0)
            return title
        }
        let label = ConversationStyle.row([title, ConversationStyle.caret(isOpen: isOpen)])
        label.minHeight = 20
        return ConversationStyle.disclosure(label, name: turn.workTimeTitle, isOpen: isOpen) { [weak self] open in
            self?.showWork(open)
        }
    }

    private func workDetailsFold(title: String? = nil, isOpen: Bool,
                                 toggle: @escaping @MainActor (Bool) -> Void) -> ToggleButton {
        let title = title ?? L10n.string("Work details")
        let words = ConversationStyle.text(title, size: ConversationStyle.captionSize, tone: .secondary,
                                           selectable: false, wraps: false)
        words.verticalAlignment = .center
        let label = ConversationStyle.row([ConversationStyle.icon(ConversationStyle.Glyph.list, size: 11), words,
                                           ConversationStyle.caret(isOpen: isOpen)])
        label.minHeight = 20
        return ConversationStyle.disclosure(label, name: title, isOpen: isOpen, toggle: toggle)
    }

    private func showWork(_ open: Bool) {
        showsWorkDetails = open
        draw()
    }

    private func liveLine(_ live: ConversationLiveWork) -> UIElement {
        let detail = TextBlock()
        liveDetail = (detail, live.steps)
        showLiveDetail()
        let key = ConversationDisclosureChoices.runKey(live.items)
        let choices = self.choices
        let single = live.items.count == 1 ? live.items[0].id : nil
        return ConversationWorkLines.liveLine(
            live, detail: detail, context: lineContext,
            startsOpen: ConversationWorkDisclosure.liveLineStartsOpen(live.items, choice: choices.choice(key))
        ) { open in
            choices.record(key, isOpen: open)
            if let single { choices.record(single, isOpen: open) }
        }
    }

    private func showLiveDetail() {
        guard let liveDetail else { return }
        let elapsed = BackgroundTasksProjection.elapsedText(since: turn.timing.startedAt ?? firstObservedAt, now: Date())
        let detail = ConversationLiveWork.detail(steps: liveDetail.steps, elapsed: elapsed)
        liveDetail.text.text = detail.isEmpty ? "" : "· " + detail
    }

    private func followTime() {
        guard liveDetail != nil, ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.liveDetail != nil else { break }
                self.showLiveDetail()
            }
            self?.ticker = nil
        }
    }

    private func statusLine(_ progress: ConversationTurnProgress) -> UIElement? {
        switch progress {
        case let .reconnecting(status):
            return ConversationStyle.row([
                ConversationStyle.icon(ConversationStyle.Glyph.sync, size: 11),
                ConversationStyle.text(status, size: ConversationStyle.captionSize, tone: .secondary)
            ], spacing: 5)
        case .thinking:
            return ConversationStyle.text(L10n.string("Thinking"), size: ConversationStyle.captionSize, tone: .tertiary)
        case .none:
            return nil
        }
    }

    private func outcomeCard(_ outcome: ConversationTurnOutcome, isTurnOutcome: Bool) -> UIElement {
        switch outcome {
        case let .error(error):
            let turnID = turn.id
            var retry: (@MainActor () -> Void)?
            if isTurnOutcome, turn.actions.canRetry, let retryTurn = context.retry { retry = { retryTurn(turnID) } }
            var row: SignInRow?
            if isTurnOutcome, let signIn = context.signIn, ProviderSignIn.asksToSignIn(error.message),
               !ProviderSignIn.needsSubscriptionPayment(error.message, harness: context.harness) {
                let kept = signInRow ?? SignInRow(signIn: signIn, offersAlways: true)
                signInRow = kept
                kept.show(context.harness)
                row = kept
            }
            var editRequest: (@MainActor () -> Void)?
            if isTurnOutcome, turn.status.isTerminal, let draft = turn.actions.failedRequestDraft,
               let restore = context.restoreRequest {
                editRequest = { restore(draft) }
            }
            return ConversationMessages.errorCard(error, harness: context.harness, retry: retry, editRequest: editRequest,
                                                  signIn: row, notices: isTurnOutcome && turn.actions.canRetry ? context.notices : nil)
        case let .usageLimit(limit, entryID):
            let made = ConversationNotices.limitCard(limit, entryID: entryID, isLatest: entryID == context.limitCardEntryID,
                                                     notices: context.notices)
            if let resetsAt = made.resetsAt {
                limitReset = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(max(1, resetsAt.timeIntervalSinceNow)))
                    guard !Task.isCancelled, let self else { return }
                    self.draw()
                }
            }
            return made.card
        }
    }

    private var editMessage: (@MainActor () -> Void)? {
        let actions = turn.actions
        guard (actions.editsTurnInComposer && actions.canEdit) || actions.editLatest != nil,
              let edit = context.editMessage else { return nil }
        let turn = self.turn
        return { edit(turn) }
    }

    private func planCard(_ plan: ConversationPlan) -> UIElement {
        let stack = StackPanel()
        stack.spacing = 6
        if let explanation = plan.explanation, !explanation.isEmpty {
            stack.children.append(ConversationStyle.text(explanation, size: ConversationStyle.calloutSize, tone: .secondary))
        }
        for step in plan.steps {
            let (glyph, tone): (String, ConversationStyle.Tone) = switch step.status {
            case .completed: (ConversationStyle.Glyph.check, .tertiary)
            case .inProgress: (ConversationStyle.Glyph.circleFill, .primary)
            case .pending, .unknown: (ConversationStyle.Glyph.circle, .secondary)
            }
            let words = ConversationStyle.text(step.text, size: ConversationStyle.calloutSize, tone: tone)
            if step.status == .completed { words.textDecorations = .strikethrough }
            stack.children.append(ConversationStyle.row([ConversationStyle.icon(glyph, size: 11), words], spacing: 8))
        }
        let frame = Border()
        frame.background = WindowsTheme.elevated.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        frame.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
        frame.child = stack
        try? AutomationProperties.setName(frame, L10n.string("Plan"))
        return frame
    }
}
