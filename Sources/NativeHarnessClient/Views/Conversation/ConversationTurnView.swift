import SwiftUI

struct ConversationTurnHandlers {
    var retry: (() -> Void)? = nil
    var edit: ((CodexComposerDraft) -> Void)? = nil
    var fork: (() -> Void)? = nil
    var editMessage: ((ConversationMessageTarget) -> Void)? = nil
    var restoreFiles: (() -> Void)? = nil
    var implementPlan: (() -> Void)? = nil
    var answerQuestion: ((String) -> Void)? = nil
    var loadMoreItems: () -> Void = {}
}

struct ConversationTurnOffers: Equatable, Sendable {
    let harness: HarnessKind
    let workspaceURL: URL
    let handlers: [Bool]
    let actions: [Bool]
    let drawsLimitCard: Bool
    let limitCardEntryID: UUID?
    let autoContinueResetsAt: Date?
    let canContinue: Bool
    let switchError: String?
    let docksRequests: Bool
    let hidesInlinePlan: Bool
    let subtaskState: HarnessActivityControlState?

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
                        actions.subtaskControls?.runInBackground != nil,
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
        subtaskState = actions.subtaskControls?.state
    }
}

extension ConversationTurn {
    var drawsLimitCard: Bool {
        if case .usageLimit = outcome { return true }
        func holdsLimit(_ items: [ConversationItem]) -> Bool {
            items.contains { if case .outcome(.usageLimit) = $0.kind { true } else { false } }
        }
        return holdsLimit(prompt) || holdsLimit(notices) || holdsLimit(work) || holdsLimit(answers)
    }
}

enum ConversationTurnAction: Hashable, Sendable {
    case fork
    case editTurn
    case editMessage
    case restoreFiles
    case copyFullResponse

    static func items(for actions: ConversationTurnActions, handlers: ConversationTurnHandlers) -> [Self] {
        var items: [Self] = []
        if handlers.fork != nil, actions.canFork { items.append(.fork) }
        if actions.editsTurnInComposer, actions.canEdit, handlers.edit != nil { items.append(.editTurn) }
        if actions.editLatest != nil, handlers.editMessage != nil { items.append(.editMessage) }
        if actions.restoreFiles != nil, handlers.restoreFiles != nil { items.append(.restoreFiles) }
        return items
    }

    var isOnAnswer: Bool { self == .fork }

    @MainActor
    func messageAction(turn: ConversationTurn, handlers: ConversationTurnHandlers,
                       harness: HarnessKind) -> ConversationMessageAction {
        if self == .copyFullResponse {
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

struct ConversationTurnView: View, Equatable {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let turn: ConversationTurn
    let part: ConversationRowPart
    let context: ConversationItemContext
    let handlers: ConversationTurnHandlers
    private let offers: ConversationTurnOffers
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

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.part == rhs.part && lhs.offers == rhs.offers && lhs.turn.isUnchanged(from: rhs.turn)
    }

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

    private var listedRuns: [ConversationWorkGrouping.Run] {
        part.drawsEnd ? ConversationLiveWork.listedRuns(turn) : ConversationWorkGrouping.runs(turn.work)
    }

    @State private var showsWorkDetails = false
    @State private var openedStretches: Set<String> = []
    @State private var choices = ConversationDisclosureChoices()
    @Environment(\.conversationFind) private var find

    private func workLine(_ item: ConversationItem, isLiveThought: Bool = false) -> ConversationWorkLine {
        ConversationWorkLine(item: item, harness: context.harness, workspaceURL: context.workspaceURL,
                             runInTerminal: context.actions.runInTerminal,
                             subtaskControls: context.actions.subtaskControls,
                             loadDetail: context.actions.loadLineDetail, isLiveThought: isLiveThought)
    }

    private func liveLine(_ live: ConversationLiveWork) -> some View {
        let key = ConversationDisclosureChoices.runKey(live.items)
        return ConversationLiveWorkLine(
            live: live, startsOpen: ConversationWorkDisclosure.liveLineStartsOpen(live.items, choice: choices.choice(key)),
            startedAt: turn.timing.startedAt
        ) { isOpen in
            choices.record(key, isOpen: isOpen)
            if live.items.count == 1 { choices.record(live.items[0].id, isOpen: isOpen) }
        } cell: { item in
            workLine(item, isLiveThought: item.id == live.thoughtID)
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

                ForEach(listedRuns) { run in
                    runView(run)
                }
            } else {
                if !offers.hidesInlinePlan, turn.status == .running, let plan = turn.plan {
                    planCard(plan)
                }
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
            } else if turn.status.isTerminal {
                waitingQuestions(handlers)
            }

            if let live {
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

            if !context.docksRequests {
                let keyed = turn.requests.first { NotificationApprovalProjection.pendingRequest(for: $0) != nil }?.id
                ForEach(turn.requests) { request in
                    ConversationRequestCard(request: request, actions: context.actions,
                                            answeredByComposerKeys: request.id == keyed)
                }
            }

            if !turn.status.isTerminal {
                waitingQuestions(handlers)
            }
        }
        .environment(\.conversationDisclosureChoices, choices)
        .accessibilityElement(children: .contain)
        .onChange(of: find?.slot(for: .container(turn.id)).revealToken ?? 0, initial: true) { _, token in
            if token > 0 { showsWorkDetails = true }
        }
    }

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
                if !isOpen {
                    Spacer(minLength: 0)
                    ConversationToolImageThumbnails(images: hidden.flatMap(\.toolPreviewImages))
                }
            }
            .padding(.vertical, stretch.opensWithAnswer ? ConversationLayout.foldBetweenMessagesInset : 0)
        }
        ForEach(ConversationWorkGrouping.runs(isOpen ? Array(stretch.work) : stretch.kept)) { run in
            runView(run, stretchWasOpened: isOpen)
        }
    }

    @ViewBuilder
    private func runView(_ run: ConversationWorkGrouping.Run, stretchWasOpened: Bool = false) -> some View {
        switch run {
        case let .single(item):
            itemView(item)
        case let .group(items):
            let key = ConversationDisclosureChoices.runKey(items)
            ConversationWorkRun(
                lines: items.map { workLine($0) }, harness: context.harness,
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

    @ViewBuilder
    private func waitingQuestions(_ handlers: ConversationTurnHandlers) -> some View {
        let waiting = CodexQuestionSkips.shared.unskipped(turn.actions.questionsToAnswer)
        if !waiting.isEmpty {
            CodexQuestionOptions(questions: waiting, onAnswer: handlers.answerQuestion)
                .id(waiting.map(\.itemID))
        }
    }

    @ViewBuilder
    private func itemView(_ item: ConversationItem) -> some View {
        if item.isReadByQuestionCard {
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

    private var requestItemID: String? {
        turn.prompt.first(where: \.isPersonMessage)?.id
    }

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
        }
    }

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

    @ViewBuilder
    private func outcomeCard(_ outcome: ConversationTurnOutcome, isTurnOutcome: Bool = true) -> some View {
        switch outcome {
        case let .error(error):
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
            UsageLimitCard(
                entryID: entryID, limit: limit, isLatest: entryID == context.limitCardEntryID,
                notices: context.actions.providerNotices
            )
        }
    }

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

private struct ConversationWorkRun: View, Equatable {
    let lines: [ConversationWorkLine]
    let harness: HarnessKind
    let startsOpen: Bool
    let onToggle: (Bool) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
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
