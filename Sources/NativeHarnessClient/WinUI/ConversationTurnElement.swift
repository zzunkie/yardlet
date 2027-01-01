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
    let signIn: ConversationSignInDoor?
    var restoreRequest: (@MainActor (CodexComposerDraft) -> Void)? = nil
    var editMessage: (@MainActor (ConversationTurn) -> Void)? = nil
    var fork: (@MainActor (ConversationTurn) -> Void)? = nil
    var restoreFiles: (@MainActor () -> Void)? = nil
    var answerQuestion: (@MainActor (String, String) -> Void)? = nil
    var answerQuestionWhileWorking: (@MainActor (String, String) -> Void)? = nil
    var answerWrittenQuestion: (@MainActor (String) -> Void)? = nil
    var writtenCard: @MainActor (String, [CodexUserQuestion]) -> CodexQuestionCard = { CodexQuestionCard(questions: .written($1)) }
    var latestEndedTurnID: String? = nil
    var implementPlan: (@MainActor (String, String) -> Void)? = nil
    var isStartingTurn = false
    var nextStepsWait: String? = nil
    var showHarnessSettings: (@MainActor () -> Void)? = nil
    var notices: TaskProviderNotices? = nil
    var limitCardEntryID: UUID? = nil
    var chooseLimitAccount: (@MainActor () -> Void)? = nil
    var chooseOtherHarness: (@MainActor () -> Void)? = nil
    var dockedPlanTurnID: String? = nil
    var suggestions: TaskSuggestionActions? = nil
    var senders: TaskMessageSenderLookup? = nil
    var agents: ConversationAgentActions? = nil
    var shellRun: (@MainActor (UUID) -> ClaudeShellCommandRun?)? = nil
    var keepEnd: @MainActor (() -> Void) -> Void = { $0() }
    var wholeTurn: @MainActor (ConversationTurn) -> ConversationTurn = { $0 }
    var redraw: @MainActor (ConversationTurnElement) -> ConversationTurnElement = { element in
        element.draw()
        return element
    }
    var holdKeyboard: @MainActor () -> Void = {}
    var loadMoreItems: (@MainActor (String) -> Void)? = nil
    var loadLineDetail: (@MainActor (String) -> Void)? = nil
    var links = ConversationLinks()
    var answers = ConversationDisclosureChoices()
    var selection: ConversationTextSelection?
    var connectorViews: ConnectorViewHost?
    var surface = PrivateFeedbackContext.Surface.localTask
    var switchMarks: [String: HarnessSwitchMark] = [:]
    var openHandoff: (@MainActor (HarnessSwitchMark) -> Void)? = nil
    var codeFont = CodeFont.shared.value
    var textScale = TextScale.shared.value
}

private extension ConversationTurnContext {
    struct Surroundings: Equatable {
        let harness: HarnessKind
        let workspaceURL: URL?
        let codeFont: WindowsCodeFont
        let textScale: WindowsTextScale
        let doors: ConversationLinks.Doors
    }

    var surroundings: Surroundings {
        Surroundings(harness: harness, workspaceURL: workspaceURL, codeFont: codeFont, textScale: textScale, doors: links.doors)
    }
}

@MainActor
final class ConversationTurnMemory {
    struct Moving {
        var pieces: [String: ConversationPieces.Piece] = [:]
        var lines: [String: ToggleButton] = [:]
        var folds: [String: ConversationWorkFold] = [:]
        var suggestionCards: [String: TaskSuggestionCard] = [:]
        var agentCards: [String: ConversationAgentCard] = [:]
        var shellRows: [String: ShellCommandRow] = [:]
        var scheduleRows: [String: ScheduleCreatedRow] = [:]
        var planCards: [String: ProposedPlanCard] = [:]
    }

    let choices = ConversationDisclosureChoices()
    let firstObservedAt = Date()
    var showsWork = false
    var openedStretches: Set<String> = []
    var shownLines: [String: Int] = [:]
    var moving: Moving?
    var planWords: String?
    weak var end: ConversationTurnElement?
}

@MainActor
final class ConversationTurnElement {
    struct Part: Equatable {
        var kind = ConversationRowPart.whole
        var folded: ConversationFoldedPart?
    }

    let view = StackPanel()
    private(set) var turn: ConversationTurn
    private(set) var part: Part
    private var context: ConversationTurnContext
    private let memory: ConversationTurnMemory
    private let pieces = ConversationPieces()
    private var folds: [String: ConversationWorkFold] = [:]
    private var drawnFolds: Set<String> = []
    private var turnedFold: (ConversationWorkFold, ConversationWorkFold.Keyboard)?
    private var foldToggles: [String: ToggleButton] = [:]
    private var lines: [String: ToggleButton] = [:]
    private var redrawnLine: (toggle: ToggleButton, state: FocusState)?
    private var liveActivity: ConversationLiveWork.Activity?
    private var liveWords = TextBlock()
    private var liveDetail: (text: TextBlock, steps: Int)?
    private var liveShimmer: TextShimmer?
    private var ticker: Task<Void, Never>?
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            ticker?.cancel()
            ticker = nil
            guard !isPaused else { return }
            showLiveDetail()
            followTime()
        }
    }
    private var limitReset: Task<Void, Never>?
    private var limitCard: (source: ConversationNotices.LimitSource, card: UIElement, resets: [UsageResetButton])?
    private var signInRow: SignInRow?
    private var heldRetry: WaitingButton?
    private var heldPlan: WaitingButton?
    private var planPromptCard: PlanPromptCard?
    private var shownChildren: [UIElement] = []
    private var nextChildren: [UIElement] = []
    private var heldFocus: [HeldFocus] = []
    private var messages: [(id: String, part: Int)] = []
    private var placesMoved: (@MainActor (String) -> Void)?
    private var suggestionCards: [String: TaskSuggestionCard] = [:]
    private var drawnSuggestions: Set<String> = []
    private var agentCards: [String: ConversationAgentCard] = [:]
    private var drawnAgents: Set<String> = []
    private var shellRows: [String: ShellCommandRow] = [:]
    private var drawnShellRows: Set<String> = []
    private var scheduleRows: [String: ScheduleCreatedRow] = [:]
    private var drawnScheduleRows: Set<String> = []
    private var planCards: [String: ProposedPlanCard] = [:]
    private var drawnPlanCards: Set<String> = []
    private var historyMarks: [@MainActor () -> Void] = []
    private var findable: [String: FindableTexts] = [:]
    private(set) var texts: [FindableTexts] = []
    var selectableTexts: [FindableTexts] { selectable.flatMap { $0() } }
    private var selectable: [@MainActor () -> [FindableTexts]] = []
    private var found: (query: String?, active: ConversationFindMatch?) = (nil, nil)
    private var told: [(item: ConversationItem, sender: TaskMessageSender)] = []

    init(turn: ConversationTurn, part: Part, memory: ConversationTurnMemory, context: ConversationTurnContext) {
        self.turn = turn
        self.part = part
        self.context = context
        self.memory = memory
        view.spacing = ConversationStyle.itemSpacing
        ScreenReader.gather(view)
        draw()
    }

    func update(_ turn: ConversationTurn, part: Part, context: ConversationTurnContext) {
        if context.surroundings != self.context.surroundings {
            pieces.forget()
            folds = [:]
            agentCards = [:]
            shellRows = [:]
            scheduleRows = [:]
            planCards = [:]
            planPromptCard = nil
            if memory.moving != nil { memory.moving = .init() }
        }
        self.turn = turn
        self.part = part
        self.context = context
        draw()
    }

    func leaveRow() {
        view.children.clear()
        shownChildren = []
        drawnFolds = []
        drawnSuggestions = []
        drawnAgents = []
        drawnShellRows = []
        drawnScheduleRows = []
        drawnPlanCards = []
        for unmark in historyMarks { unmark() }
        historyMarks = []
        letMove()
        pieces.forget()
    }

    private func letMove() {
        guard var moving = memory.moving else { return }
        let left = pieces.left()
        moving.pieces.merge(left) { _, left in left }
        moving.lines.merge(lines.filter { left["item:" + $0.key] != nil }) { _, left in left }
        moving.folds.merge(folds.filter { !drawnFolds.contains($0.key) }) { _, left in left }
        moving.suggestionCards.merge(suggestionCards.filter { !drawnSuggestions.contains($0.key) }) { _, left in left }
        moving.agentCards.merge(agentCards.filter { !drawnAgents.contains($0.key) }) { _, left in left }
        moving.shellRows.merge(shellRows.filter { !drawnShellRows.contains($0.key) }) { _, left in left }
        moving.scheduleRows.merge(scheduleRows.filter { !drawnScheduleRows.contains($0.key) }) { _, left in left }
        moving.planCards.merge(planCards.filter { !drawnPlanCards.contains($0.key) }) { _, left in left }
        memory.moving = moving
    }

    private func takeMoving() {
        guard let moving = memory.moving else { return }
        memory.moving = .init()
        pieces.take(moving.pieces)
        lines.merge(moving.lines) { own, _ in own }
        folds.merge(moving.folds) { own, _ in own }
        suggestionCards.merge(moving.suggestionCards) { own, _ in own }
        agentCards.merge(moving.agentCards) { own, _ in own }
        shellRows.merge(moving.shellRows) { own, _ in own }
        scheduleRows.merge(moving.scheduleRows) { own, _ in own }
        planCards.merge(moving.planCards) { own, _ in own }
    }

    func holds(_ block: FrameworkElement) -> Bool {
        shownChildren.contains { $0 === block } || textBlocks.contains { $0 === block }
    }

    var blocks: [FrameworkElement] { shownChildren.compactMap { $0 as? FrameworkElement } }

    var textBlocks: [TextBlock] { texts.flatMap { texts in texts.selectable().compactMap(texts.block(at:)) } }

    private var choices: ConversationDisclosureChoices { memory.choices }

    private var turnID: String { ConversationTurnRows.turnID(ofPart: turn.id) ?? turn.id }

    private var foldsWork: Bool { part.folded != nil || (part.kind == .whole && turn.foldsWork) }

    var answersWrittenQuestions: Bool { isLatestEnded(in: context) }

    func isLatestEnded(in context: ConversationTurnContext) -> Bool {
        part.kind.drawsEnd && turnID == context.latestEndedTurnID
    }

    private(set) var switchMark: HarnessSwitchMark?

    func switchMark(in context: ConversationTurnContext) -> HarnessSwitchMark? {
        part.kind.continuesTurn ? nil : context.switchMarks[turnID]
    }

    private var wholeTurn: ConversationTurn { part.kind == .whole ? turn : context.wholeTurn(turn) }

    private var live: ConversationLiveWork? {
        let stepsBefore: Int
        switch part.kind {
        case .whole: stepsBefore = 0
        case let .tail(steps): stepsBefore = steps
        case .head, .middle: return nil
        }
        return ConversationLiveWork.make(turn, harness: context.harness, workspaceURL: context.workspaceURL,
                                         stepsBefore: stepsBefore)
    }

    private var lineContext: ConversationLineContext {
        ConversationLineContext(harness: context.harness, workspaceURL: context.workspaceURL, choices: choices, links: context.links,
                                connectorViews: context.connectorViews, agents: context.agents,
                                loadDetail: context.loadLineDetail)
    }

    func draw() {
        takeMoving()
        if part.kind.drawsEnd { memory.end = self }
        nextChildren = []
        heldFocus = []
        messages = []
        told = []
        redrawnLine = nil
        drawnFolds = []
        drawnSuggestions = []
        drawnAgents = []
        drawnShellRows = []
        drawnScheduleRows = []
        drawnPlanCards = []
        findable = [:]
        texts = []
        selectable = []
        for unmark in historyMarks { unmark() }
        historyMarks = []
        liveDetail = nil
        limitReset?.cancel()
        limitReset = nil
        view.margin = Thickness(left: 0, top: part.kind.continuesTurn ? ConversationStyle.itemSpacing - ConversationStyle.turnSpacing : 0,
                                right: 0, bottom: 0)
        let foldsWork = foldsWork, live = live
        let workShows = !foldsWork || memory.showsWork, opensWork = part.folded?.opensWork ?? turn.opensFoldedWork
        let isDocked = turn.status == .running && turn.id == context.dockedPlanTurnID
        let plan = isDocked ? nil : turn.plan

        switchMark = switchMark(in: context)
        if let switchMark {
            put("switch", from: switchMark) { [weak self] in
                DesignSwitchDivider.element(switchMark) { self?.context.openHandoff?(switchMark) }
            }
        }
        for item in turn.prompt { add(item, offersEdit: wholeTurn.place(of: item).isRequest) }
        for item in turn.notices { add(item) }
        if turn.showsHeader, turn.showsWorkTime || (foldsWork && opensWork) { putHeader(canExpand: foldsWork && opensWork) }
        if workShows {
            if let plan { put("plan", from: plan) { planCard(plan) } }
            let runs = part.kind.drawsEnd ? ConversationLiveWork.listedRuns(turn) : ConversationWorkGrouping.runs(turn.work)
            for run in runs { add(run, foldsWork: foldsWork, stretchWasOpened: false) }
        } else {
            if turn.status == .running, let plan { put("plan", from: plan) { planCard(plan) } }
            for stretch in ConversationWorkGrouping.stretchesWhenFolded(turn, in: part.folded, live: live) {
                add(stretch, foldsWork: foldsWork)
            }
        }
        for item in turn.answers { add(item) }
        if let plan = turn.actions.planToImplement, context.implementPlan != nil {
            if RequestLook.plan.isDesign {
                let card = planPromptCard ?? PlanPromptCard(memory)
                planPromptCard = card
                if let held = card.heldFocus { heldFocus.append(held) }
                card.implement = { [weak self] in self?.implement(plan) }
                card.askForChanges = context.answerWrittenQuestion
                card.wait = context.nextStepsWait
                put(waiting(card.view))
            } else {
                put("implement", from: [plan, "\(context.isStartingTurn)"]) { waiting(planPrompt(plan)) }
                showWait(on: heldPlan)
            }
        }
        if let answered = turn.actions.answeredQuestions, let make = context.questionCard {
            place(make(turn, answered.questions, answered.answers, nil))
        } else if turn.status.isTerminal, case let waiting = CodexQuestionSkips.shared.unskipped(turn.actions.questionsToAnswer),
                  !waiting.isEmpty, let make = context.questionCard {
            let turnID = turnID
            var send: (@MainActor (String) -> Void)?
            if let answer = context.answerQuestion { send = { text in answer(turnID, text) } }
            place(make(turn, waiting, nil, send))
        }
        if let live {
            put(live)
        } else if workShows, part.kind.drawsEnd {
            put("progress", from: turn.progress) { statusLine(turn.progress) }
        }
        if workShows, turn.hasMoreItems, let loadMoreItems = context.loadMoreItems {
            put("more", from: turnID) { Self.moreItems(turnID, load: loadMoreItems) }
        }
        if let outcome = turn.outcome { put(outcome, id: "outcome", isTurnOutcome: true) }
        if !turn.status.isTerminal, case let waiting = CodexQuestionSkips.shared.unskipped(turn.actions.questionsToAnswer),
           !waiting.isEmpty, let make = context.questionCard {
            let turnID = turnID
            var send: (@MainActor (String) -> Void)?
            if let answer = context.answerQuestionWhileWorking { send = { text in answer(turnID, text) } }
            place(make(turn, waiting, nil, send))
        }
        letMove()
        pieces.finishDrawing()
        let handOver = keyboardOfTurnedRun(foldedUnder: foldsWork && opensWork ? foldToggles["header"] : nil)
        if handOver != nil { context.holdKeyboard() }
        view.keepChildren(nextChildren, shown: shownChildren)
        shownChildren = nextChildren
        nextChildren = []
        for held in heldFocus { held.restore() }
        heldFocus = []
        handOver?()
        turnedFold = nil
        folds = folds.filter { drawnFolds.contains($0.key) }
        lines = lines.filter { showsLine($0.key) }
        suggestionCards = suggestionCards.filter { drawnSuggestions.contains($0.key) }
        agentCards = agentCards.filter { drawnAgents.contains($0.key) }
        shellRows = shellRows.filter { drawnShellRows.contains($0.key) }
        scheduleRows = scheduleRows.filter { drawnScheduleRows.contains($0.key) }
        planCards = planCards.filter { drawnPlanCards.contains($0.key) }
        markFound()
        followTime()
        placesMoved?(turn.id)
    }

    func followPlaces(_ moved: @escaping @MainActor (String) -> Void) {
        placesMoved = moved
        view.sizeChanged.addHandler { [weak self] _, _ in
            if let self { self.placesMoved?(self.turn.id) }
        }
        moved(turn.id)
    }

    var markedRow: ConversationMarkFeed.Row? {
        let height = Double(view.desiredSize.height)
        guard height > 0 else { return nil }
        let parts = shownChildren.prefix((messages.last?.part ?? -1) + 1).map { CGFloat($0.desiredSize.height) }
        return .init(parts, lead: view.margin.top, spacing: ConversationStyle.itemSpacing,
                     height: height + ConversationStyle.turnSpacing, messages: messages)
    }

    func block(of messageID: String) -> FrameworkElement? {
        messages.first { $0.id == messageID }.flatMap { message in
            shownChildren.indices.contains(message.part) ? shownChildren[message.part] as? FrameworkElement : nil
        }
    }

    private func waiting(_ card: UIElement) -> UIElement {
        PressUnderWay.show(context.isStartingTurn, on: card)
        return card
    }

    private func planPrompt(_ plan: String) -> UIElement {
        let stack = StackPanel()
        stack.spacing = 8
        let question = ConversationStyle.prose(L10n.string("Implement this plan?"), size: 13)
        question.fontWeight = UWP.FontWeight(weight: 500)
        stack.children.append(question)
        let button = ConversationStyle.prominentButton(L10n.string("Yes, implement this plan")) { [weak self] in
            self?.implement(plan)
        }
        let held = WaitingButton(button)
        held.view.horizontalAlignment = .left
        heldPlan = held
        stack.children.append(held.view)
        return stack
    }

    private func implement(_ plan: String) {
        context.implementPlan?(turnID, plan)
    }

    private func showWait(on held: WaitingButton?) {
        held?.show(isReady: context.nextStepsWait == nil, reason: context.nextStepsWait)
    }

    private static func moreItems(_ turnID: String, load: @escaping @MainActor (String) -> Void) -> UIElement {
        let words = ConversationStyle.text(L10n.string("Load more items"), size: ConversationStyle.captionSize,
                                           selectable: false, wraps: false)
        words.foreground = WindowsTheme.accentText.brush
        let more = HyperlinkButton()
        more.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        more.content = words
        try? AutomationProperties.setName(more, L10n.string("Load more items"))
        try? AutomationProperties.setHelpText(more, L10n.string("Load the next page of items for this turn."))
        more.click.addHandler { _, _ in load(turnID) }
        return more
    }

    func mark(_ query: String?, active: ConversationFindMatch?) {
        found = (query, active)
        markFound()
    }

    private func markFound() {
        for (id, texts) in findable {
            texts.mark(found.query, active: found.active?.unitID == id ? found.active?.location : nil)
        }
    }

    func reveal(call callID: String) {
        for fold in folds.values { fold.reveal { $0.isCall(callID) } }
    }

    func hides(_ match: ConversationFindMatch) -> Bool {
        foldsWork && !memory.showsWork && findable[match.unitID] == nil
    }

    func place(of match: ConversationFindMatch) -> (block: TextBlock, fraction: Double)? {
        findable[match.unitID]?.place(of: match.location)
    }

    private func put(_ element: UIElement) {
        nextChildren.append(element)
    }

    private func put<Source: Equatable>(_ id: String, from source: Source, make: () -> UIElement?) {
        if let piece = pieces.element(id, from: source, make: { _ in make() }) { put(piece.element) }
    }

    private func put<Source: Equatable>(line id: String, from source: Source, before: () -> FindableTexts? = { nil },
                                        make: (FindableTexts) -> UIElement?) {
        guard let piece = pieces.element(id, from: source, keepsTexts: true, before: before, make: make) else { return }
        selectable.append { [piece.texts] }
        put(piece.element)
    }

    private func put(_ fold: ConversationWorkFold) {
        selectable.append { fold.texts }
        put(fold.view)
    }

    private func put<Source: Equatable>(_ item: ConversationItem, message: String, from source: Source,
                                        make: (FindableTexts) -> UIElement?) {
        let piece = pieces.element("item:" + item.id, from: source) { texts in
            texts.menu = MessageTextMenu(details: { item.copyDetails }) { message }
            return make(texts)
        }
        guard let piece else { return }
        register(piece.texts, of: item)
        put(piece.element)
    }

    private func put(_ item: ConversationItem, text: String, isCommentary: Bool, isStreaming: Bool) {
        let message = pieces.message(item, text: text, isCommentary: isCommentary, isStreaming: isStreaming,
                                     harness: context.harness, links: context.links, answers: context.answers)
        message.copies { item.copyDetails }
        let asking = answersWrittenQuestions && item.id == turn.answers.last?.id ? asking(in: item) : nil
        if asking == nil, message.questions.holdsKeyboard { context.holdKeyboard() }
        message.questions.asking = asking
        message.offer(isCommentary ? .init() : buttons(on: item), sentAt: item.recordedAt, make: views(of:))
        if let label = message.labelTexts { selectable.append { [label] } }
        register(message.texts, of: item)
        put(message.view)
    }

    private func asking(in item: ConversationItem) -> WrittenQuestions.Asking? {
        guard let answer = context.answerWrittenQuestion else { return nil }
        let place = turnID + "\n" + item.id
        return .init(card: { [weak self, card = context.writtenCard] questions, path in
            let card = card(place + "\n" + path.map(String.init).joined(separator: "."), questions)
            if let held = card.heldFocus { self?.heldFocus.append(held) }
            return card
        }, answer: answer)
    }

    private func register(_ texts: FindableTexts, of item: ConversationItem) {
        findable[item.id] = texts
        self.texts.append(texts)
        selectable.append { [texts] }
        texts.menu?.selection = context.selection
    }

    private func place(_ card: CodexQuestionCard) {
        if let held = card.heldFocus { heldFocus.append(held) }
        card.selection = context.selection
        selectable.append { [weak card] in [card?.texts].compactMap(\.self) }
        put(card.claimed(by: view))
    }

    private func place(_ card: RequestCard) {
        if let held = card.heldFocus { heldFocus.append(held) }
        card.selection = context.selection
        selectable.append { [weak card] in [card?.texts].compactMap(\.self) }
        put(card.claimed(by: view))
    }

    private func add(_ item: ConversationItem, offersEdit: Bool = false) {
        guard !item.isReadByQuestionCard else { return }
        let drawnBefore = nextChildren.count
        draw(item, offersEdit: offersEdit)
        switch item.kind {
        case .userMessage, .scheduledTaskMessage:
            if nextChildren.count > drawnBefore { messages.append((item.id, nextChildren.count - 1)) }
        default: break
        }
        guard item.isHistoryMatch, nextChildren.count > drawnBefore, let element = nextChildren.last,
              let unmark = ConversationStyle.markHistoryMatch(element) else { return }
        historyMarks.append(unmark)
    }

    private func draw(_ item: ConversationItem, offersEdit: Bool) {
        switch item.kind {
        case let .request(request):
            place(context.card(request, turn))
        case let .outcome(outcome):
            put(outcome, id: "outcome:" + item.id, isTurnOutcome: false)
        case let .userMessage(text, images):
            let edit = offersEdit ? editMessage : nil, buttons = self.buttons(on: item), sender = sender(of: item)
            let from = taskSender(of: item, canOpen: sender != nil)
            if let from { told.append((item, from)) }
            let source = SentSource(item: item, offersEdit: edit != nil, buttons: buttons, opensSender: sender != nil, sender: from)
            let links = context.links, answers = context.answers
            put(item, message: text, from: source) { texts in
                ConversationMessages.sent(item, text: text, images: images, edit: edit, more: views(of: buttons), texts: texts,
                                          sender: sender, from: from, links: links, choices: answers)
            }
        case let .compaction(compaction):
            put("item:" + item.id, from: item) { ConversationNotices.compaction(compaction) }
        case let .scheduledTaskMessage(message):
            let answers = context.answers
            put(item, message: message.instructions, from: item) { texts in
                ConversationMessages.scheduled(message, id: item.id, sentAt: item.recordedAt, texts: texts, choices: answers)
            }
        case let .answer(text, isStreaming):
            put(item, text: text, isCommentary: false, isStreaming: isStreaming)
        case let .commentary(text, isStreaming):
            put(item, text: text, isCommentary: true, isStreaming: isStreaming)
        case .taskSuggestion:
            offer(.suggestions([item]))
        case let .subagent(subagent):
            show(subagent, of: item)
        case let .shellCommand(message, entryID):
            show(message, entryID: entryID, of: item)
        case let .proposedPlan(text, isWriting):
            show(plan: text, isWriting: isWriting, of: item)
        case let .scheduleCreated(creation):
            drawnScheduleRows.insert(item.id)
            let row = scheduleRows[item.id] ?? ScheduleCreatedRow(creation, doors: context.links.schedules)
            scheduleRows[item.id] = row
            put(row.view)
        case let .settingChanged(change):
            put("item:" + item.id, from: item) { ConversationResultRow.setting(change, links: context.links) }
        case let .notice(notice):
            put("item:" + item.id, from: item) { ConversationNotices.provider(notice) }
        default:
            let before = { self.folds.values.lazy.compactMap { $0.texts(of: item.id) }.first }
            put(line: "item:" + item.id, from: item, before: before) { texts in
                let made = ConversationWorkFold.MadeToggle()
                var context = lineContext
                context.texts = texts
                context.made = made
                let line = ConversationWorkLines.line(for: item, context: context)
                if let state = lines[item.id]?.focusState, state != .unfocused { redrawnLine = made.toggle.map { ($0, state) } }
                lines[item.id] = made.toggle
                return line
            }
        }
    }

    private func show(_ subagent: ConversationSubagent, of item: ConversationItem) {
        drawnAgents.insert(item.id)
        if let card = agentCards[item.id] {
            card.update(item, subagent, actions: context.agents)
            put(card.view)
        } else {
            let card = ConversationAgentCard(item, subagent, actions: context.agents, choices: choices)
            agentCards[item.id] = card
            put(card.view)
        }
    }

    private func show(plan text: String, isWriting: Bool, of item: ConversationItem) {
        drawnPlanCards.insert(item.id)
        if let card = planCards[item.id] {
            card.show(text, isWriting: isWriting)
            register(card.texts, of: item)
            put(card.view)
        } else {
            let card = ProposedPlanCard(text, id: item.id, isWriting: isWriting,
                                        dialect: TranscriptMarkdownDialect(messagesOf: context.harness), links: context.links,
                                        answers: context.answers)
            planCards[item.id] = card
            register(card.texts, of: item)
            put(card.view)
        }
    }

    private func sender(of item: ConversationItem) -> ConversationMessages.Sender? {
        guard let message = item.taskMessage, let id = UUID(uuidString: message.senderID),
              context.suggestions?.canOpenTask(id) == true, context.links.openTask != nil else { return nil }
        let links = context.links
        return .init(link: TaskLink.url(id), links: links)
    }

    var hasSenders: Bool { !told.isEmpty }

    var hasOtherSenders: Bool {
        told.reduce(false) { changed, told in
            taskSender(of: told.item, canOpen: self.sender(of: told.item) != nil) != told.sender || changed
        }
    }

    private func taskSender(of item: ConversationItem, canOpen: Bool) -> TaskMessageSender? {
        guard ConversationStyle.look.isDesign, let message = item.taskMessage else { return nil }
        return context.senders?.sender(of: message, canOpen: canOpen)
            ?? TaskMessageSender.resolve(message, receiver: .init(), peer: nil, canOpen: canOpen)
    }

    private func show(_ message: ClaudeBashMessage, entryID: UUID, of item: ConversationItem) {
        drawnShellRows.insert(item.id)
        let row = shellRows[item.id] ?? ShellCommandRow(message, entryID: entryID, run: context.shellRun, links: context.links,
                                                        keepEnd: context.keepEnd)
        row.update(message)
        shellRows[item.id] = row
        put(row.view)
    }

    private func offer(_ run: ConversationWorkGrouping.Run) {
        guard case let .suggestions(items) = run else { return }
        let suggestions = items.compactMap { item -> ConversationTaskSuggestion? in
            if case let .taskSuggestion(suggestion) = item.kind { return suggestion }
            return nil
        }
        drawnSuggestions.insert(run.id)
        if let card = suggestionCards[run.id] {
            card.update(suggestions, actions: context.suggestions, links: context.links)
            put(card.view)
        } else {
            let card = TaskSuggestionCard(suggestions, actions: context.suggestions, links: context.links)
            card.holdKeyboard = { [weak self] in self?.context.holdKeyboard() }
            suggestionCards[run.id] = card
            put(card.view)
        }
    }

    private func add(_ run: ConversationWorkGrouping.Run, foldsWork: Bool, stretchWasOpened: Bool) {
        switch run {
        case let .single(item):
            add(item)
        case let .group(items):
            let key = ConversationDisclosureChoices.runKey(items)
            let choices = self.choices, context = lineContext
            let showsWork = memory.showsWork
            let opening = ConversationWorkDisclosure.Opening(items, putAway: choices.putAway(key),
                                                             workWasOpened: foldsWork && (showsWork || stretchWasOpened))
            let fold = fold(key ?? "run")
            stand(fold, as: nil)
            fold.onToggle = { open in choices.record(key, isOpen: open, of: items) }
            keepLines(of: fold, key: key)
            if !fold.shows(items, opening: opening) {
                let face = ConversationWorkLines.GroupFace(items, context: context)
                fold.show(items, context: context, source: face, opening: opening, choice: choices.choice(key)) {
                    ConversationWorkLines.groupHead(face, texts: fold.headTexts?.renewed() ?? FindableTexts())
                }
            }
            put(fold)
        case .suggestions:
            offer(run)
        }
    }

    private func keepLines(of fold: ConversationWorkFold, key: String?) {
        guard let key else { return }
        fold.onLines = { [weak memory] goal in memory?.shownLines[key] = goal }
        if let goal = memory.shownLines[key] { fold.reach(goal) }
    }

    private func fold(_ id: String) -> ConversationWorkFold {
        var id = id
        while drawnFolds.contains(id) { id += "+" }
        drawnFolds.insert(id)
        let fold = folds[id] ?? ConversationWorkFold(context: lineContext)
        fold.linesArrived = { [weak selection = context.selection] in selection?.contentChanged() }
        folds[id] = fold
        return fold
    }

    private func stand(_ fold: ConversationWorkFold, as live: ConversationLiveWork?) {
        if fold.isLive != (live != nil), let keyboard = fold.keyboard { turnedFold = (fold, keyboard) }
        fold.stand(as: live)
    }

    private func keyboardOfTurnedRun(foldedUnder header: ToggleButton?) -> (@MainActor () -> Void)? {
        func give(_ keyboard: ConversationWorkFold.Keyboard, to toggle: ToggleButton) -> @MainActor () -> Void {
            { [view] in
                try? view.updateLayout()
                toggle.focusInPlace(keyboard.state)
            }
        }
        if let redrawnLine { return give(.init(state: redrawnLine.state), to: redrawnLine.toggle) }
        if let (fold, keyboard) = turnedFold { return { if fold.keyboard == nil { fold.take(keyboard) } } }
        for (id, fold) in folds where !drawnFolds.contains(id) {
            guard let keyboard = fold.keyboard else { continue }
            let line = ([keyboard.line].compactMap(\.self) + fold.itemIDs).first { showsLine($0) && lines[$0] != nil }
                .flatMap { lines[$0] }
            return (line ?? header).map { give(keyboard, to: $0) }
        }
        for (id, toggle) in lines where toggle.focusState != .unfocused && !showsLine(id) {
            let keyboard = ConversationWorkFold.Keyboard(line: id, state: toggle.focusState)
            let run = drawnFolds.first { folds[$0]?.itemIDs.contains(id) == true }.flatMap { folds[$0] }
            if let run { return { run.take(keyboard) } }
            return header.map { give(keyboard, to: $0) }
        }
        return nil
    }

    private func showsLine(_ id: String) -> Bool { pieces.shows("item:" + id) }

    struct WorkKeyboard {
        var line: String?
        var items: [String] = []
        let state: FocusState
    }

    var workKeyboard: WorkKeyboard? {
        for fold in folds.values {
            guard let keyboard = fold.keyboard else { continue }
            return WorkKeyboard(line: keyboard.line, items: fold.itemIDs, state: keyboard.state)
        }
        if let line = lines.first(where: { $0.value.focusState != .unfocused }) {
            return WorkKeyboard(line: line.key, items: [line.key], state: line.value.focusState)
        }
        return foldToggles.values.first { $0.focusState != .unfocused }.map { WorkKeyboard(state: $0.focusState) }
    }

    func take(_ keyboard: WorkKeyboard) -> Bool {
        let wanted = [keyboard.line].compactMap(\.self) + keyboard.items
        if let line = wanted.first(where: { showsLine($0) && lines[$0] != nil }).flatMap({ lines[$0] }) {
            line.focusInPlace(keyboard.state)
            return true
        }
        guard let run = drawnFolds.lazy.compactMap({ self.folds[$0] }).first(where: { fold in
            fold.itemIDs.contains { keyboard.items.contains($0) }
        }) else { return false }
        run.take(.init(line: keyboard.line, state: keyboard.state))
        return true
    }

    func takeAtHeader(_ keyboard: WorkKeyboard) -> Bool {
        guard pieces.shows("header"), let header = foldToggles["header"] else { return false }
        header.focusInPlace(keyboard.state)
        return true
    }

    private func add(_ stretch: ConversationWorkStretch, foldsWork: Bool) {
        let folds = stretch.message != nil && stretch.hidesWork
        let isOpen = folds && memory.openedStretches.contains(stretch.id)
        if let message = stretch.message { add(message) }
        if folds {
            let id = stretch.id, foldID = "fold:" + id, hidden = stretch.hidden
            let title = ConversationWorkStretch.foldTitle(hiding: hidden, harness: context.harness)
            let pictures = isOpen ? [] : hidden.flatMap { $0.toolPictures(in: context.links.workspace) }
            put(line: foldID, from: FoldSource(title: title, isOpen: isOpen, isInset: stretch.opensWithAnswer,
                                               pictures: pictures.map(\.key))) { texts in
                let fold = workDetailsFold(title: title, isOpen: isOpen, texts: texts) { [weak self] open in
                    self?.redraw(foldID) { element in
                        if open { element.memory.openedStretches.insert(id) } else { element.memory.openedStretches.remove(id) }
                        element.draw()
                        return element
                    }
                }
                keepFold(fold, as: foldID)
                let line = Grid()
                SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
                line.children.append(fold)
                if let thumbnails = ConversationImages.thumbnails(pictures) {
                    thumbnails.margin = Thickness(left: 2, top: 0, right: 0, bottom: 0)
                    try? Grid.setColumn(thumbnails, 1)
                    line.children.append(thumbnails)
                }
                if stretch.opensWithAnswer {
                    let inset = -ConversationStyle.itemSpacing / 2
                    line.margin = Thickness(left: 0, top: inset, right: 0, bottom: inset)
                }
                return line
            }
        }
        for run in ConversationWorkGrouping.runs(isOpen ? Array(stretch.work) : stretch.kept) {
            add(run, foldsWork: foldsWork, stretchWasOpened: isOpen)
        }
    }

    private func putHeader(canExpand: Bool) {
        let time = turn.showsWorkTime ? turn.workTimeTitle : nil
        put(line: "header", from: FoldSource(title: time, isOpen: memory.showsWork, canExpand: canExpand)) { texts in
            header(time: time, canExpand: canExpand, texts: texts)
        }
    }

    private func header(time: String?, canExpand: Bool, texts: FindableTexts) -> UIElement {
        let isOpen = memory.showsWork
        guard let time else {
            let fold = workDetailsFold(isOpen: isOpen, texts: texts) { [weak self] open in self?.showWork(open) }
            keepFold(fold, as: "header")
            return fold
        }
        let title = ConversationStyle.text(time, size: ConversationStyle.summarySize, tone: .secondary,
                                           selectable: false, wraps: false)
        title.verticalAlignment = .center
        texts.add(line: title, at: .text, showing: time) { [title] }
        guard canExpand else {
            title.margin = Thickness(left: 2, top: 0, right: 2, bottom: 0)
            return title
        }
        let label = ConversationStyle.row([title, ConversationStyle.caret(isOpen: isOpen)], shortening: 0)
        label.minHeight = 20
        let fold = ConversationStyle.disclosure(label, name: time, isOpen: isOpen) { [weak self] open in
            self?.showWork(open)
        }
        fold.margin = Thickness(left: 0, top: -2, right: 0, bottom: -2)
        keepFold(fold, as: "header")
        return fold
    }

    private func keepFold(_ toggle: ToggleButton, as id: String) {
        if let state = foldToggles[id]?.focusState, state != .unfocused { redrawnLine = (toggle, state) }
        foldToggles[id] = toggle
    }

    private func workDetailsFold(title: String? = nil, isOpen: Bool, texts: FindableTexts,
                                 toggle: @escaping @MainActor (Bool) -> Void) -> ToggleButton {
        let title = title ?? L10n.string("Work details")
        let words = ConversationStyle.text(title, size: ConversationStyle.summarySize, tone: .secondary,
                                           selectable: false, wraps: false)
        words.verticalAlignment = .center
        texts.add(line: words, at: .text, showing: title) { [words] }
        let symbol = ConversationStyle.look.showsFoldSymbol ? [ConversationStyle.icon(ConversationStyle.Glyph.list, size: 11)] : []
        let label = ConversationStyle.row(symbol + [words, ConversationStyle.caret(isOpen: isOpen)], shortening: symbol.count)
        label.minHeight = 20
        return ConversationStyle.disclosure(label, name: title, isOpen: isOpen, toggle: toggle)
    }

    private func showWork(_ open: Bool) {
        redraw("header") { element in
            element.memory.showsWork = open
            return element.context.redraw(element)
        }
    }

    private func redraw(_ foldID: String, change: (ConversationTurnElement) -> ConversationTurnElement) {
        let focus = foldToggles[foldID]?.focusState ?? .unfocused
        if focus != .unfocused { context.holdKeyboard() }
        let element = change(self)
        guard focus != .unfocused, let fold = element.foldToggles[foldID] else { return }
        try? element.view.updateLayout()
        fold.focusInPlace(focus)
    }

    private func put(_ live: ConversationLiveWork) {
        let context = lineContext
        let head = {
            self.liveWords = TextBlock()
            self.liveShimmer = nil
            return ConversationWorkLines.liveHead(.init(live, context: context), detail: self.liveWords) { words in
                self.liveShimmer = TextShimmer(words)
            }
        }
        if let key = ConversationDisclosureChoices.runKey(live.items) {
            let fold = fold(key), choices = self.choices
            stand(fold, as: live)
            let single = live.items.count == 1 ? live.items[0].id : nil
            fold.onToggle = { open in
                choices.record(key, isOpen: open, of: live.items)
                if let single { choices.record(single, isOpen: open) }
            }
            keepLines(of: fold, key: key)
            let opening = ConversationWorkDisclosure.Opening(live.items, putAway: choices.putAway(key))
            if liveActivity != live.activity || !fold.shows(live.items, opening: opening) {
                fold.show(live.items, context: context, source: ConversationWorkLines.LiveFace(live, context: context),
                          opening: opening, choice: choices.choice(key), head: head)
            }
            put(fold)
        } else {
            put("live", from: live.activity) {
                let label = head().label
                label.margin = Thickness(left: 2, top: 0, right: 2, bottom: 0)
                try? AutomationProperties.setName(label, live.activity.text)
                return label
            }
        }
        liveActivity = live.activity
        liveDetail = (liveWords, live.steps)
        showLiveDetail()
    }

    private func showLiveDetail() {
        guard let liveDetail else { return }
        let elapsed = BackgroundTasksProjection.elapsedText(since: turn.timing.startedAt ?? memory.firstObservedAt, now: Date())
        let detail = ConversationLiveWork.detail(steps: liveDetail.steps, elapsed: elapsed)
        let words = detail.isEmpty ? "" : "· " + detail
        if liveDetail.text.text != words { liveDetail.text.text = words }
    }

    private func followTime() {
        guard !isPaused, liveDetail != nil, ticker == nil else { return }
        ticker = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                guard self.liveDetail != nil else { return self.ticker = nil }
                self.showLiveDetail()
                self.liveShimmer?.tick()
            }
        }
    }

    private func statusLine(_ progress: ConversationTurnProgress) -> UIElement? {
        switch progress {
        case let .reconnecting(status):
            return ConversationStyle.line(
                ConversationStyle.icon(ConversationStyle.Glyph.sync, size: 11),
                ConversationStyle.prose(status, size: ConversationStyle.captionSize, tone: .secondary), spacing: 5
            )
        case .thinking:
            return ConversationStyle.prose(L10n.string("Thinking"), size: ConversationStyle.captionSize, tone: .tertiary)
        case .none:
            return nil
        }
    }

    private func put(_ outcome: ConversationTurnOutcome, id: String, isTurnOutcome: Bool) {
        switch outcome {
        case let .error(error):
            let harness = context.harness, canRetry = isTurnOutcome && turn.actions.canRetry
            var row: SignInRow?
            if isTurnOutcome, let signIn = context.signIn, SignInRow.isOffered(for: error.message, harness: harness) {
                let kept = signInRow ?? SignInRow(signIn: signIn.signIn, taskID: signIn.taskID)
                signInRow = kept
                kept.show(context.harness)
                row = kept
            }
            let editsRequest = isTurnOutcome && turn.status.isTerminal && context.restoreRequest != nil
            let source = ErrorSource(
                error: error, retries: canRetry && context.retry != nil,
                draft: editsRequest ? turn.actions.failedRequestDraft : nil,
                otherAccount: canRetry ? context.notices?.paymentRecovery(for: error.message, harness: harness)?.name : nil,
                switchError: canRetry && ProviderSignIn.needsSubscriptionPayment(error.message, harness: harness)
                    ? context.notices?.switchError : nil,
                movingAccount: isTurnOutcome && ProviderSignIn.needsSubscriptionPayment(error.message, harness: harness)
                    ? context.notices?.movingAccount : nil,
                isArchived: isTurnOutcome && context.notices?.unarchive != nil && CodexThreadArchived.explains(error.message),
                opensSettings: error.entryID != nil && context.showHarnessSettings != nil, asksToSignIn: row != nil,
                isStarting: canRetry && context.isStartingTurn)
            put(id, from: source) { source.isStarting ? waiting(errorCard(source, signIn: row)) : errorCard(source, signIn: row) }
            if source.retries { showWait(on: heldRetry) }
        case let .usageLimit(limit, entryID):
            let isLatest = entryID == context.limitCardEntryID
            let source = ConversationNotices.LimitSource(limit, entryID: entryID, isLatest: isLatest, notices: context.notices,
                                                         choosesAccount: context.chooseLimitAccount != nil,
                                                         choosesHarness: context.chooseOtherHarness != nil)
            if let resetsAt = source.waitsForReset {
                limitReset = Task { @MainActor [weak self] in
                    await UsageLimitAutoContinue.wait(until: resetsAt)
                    guard !Task.isCancelled, let self else { return }
                    self.draw()
                }
            }
            let kept = limitCard.flatMap { $0.source == source ? $0 : nil }
            for reset in kept?.resets ?? [] { reset.lookAgain() }
            let shown = kept ?? {
                let made = ConversationNotices.limitCard(source, notices: context.notices, now: { [weak self] in self?.context.notices },
                                                         chooseAccount: { [weak self] in self?.context.chooseLimitAccount?() },
                                                         chooseHarness: { [weak self] in self?.context.chooseOtherHarness?() })
                return (source, made.card, made.resets)
            }()
            limitCard = shown
            put(isLatest ? waiting(shown.card) : shown.card)
        }
    }

    private func errorCard(_ source: ErrorSource, signIn: SignInRow?) -> UIElement {
        let turnID = turnID, error = source.error, harness = context.harness
        let retry: @MainActor () -> Void = { [weak self] in self?.context.retry?(turnID) }
        let settings: @MainActor () -> Void = { [weak self] in self?.context.showHarnessSettings?() }
        let continueElsewhere: @MainActor () -> Void = { [weak self] in
            self?.context.notices?.paymentRecovery(for: error.message, harness: harness)?.resume()
        }
        let unarchive: @MainActor () async -> Void = { [weak self] in await self?.context.notices?.unarchive?() }
        let editRequest = source.draft.map { draft -> @MainActor () -> Void in
            { [weak self] in self?.context.restoreRequest?(draft) }
        }
        return ConversationMessages.errorCard(error, harness: harness, retry: source.retries ? retry : nil,
                                              holdRetry: { [weak self] in self?.heldRetry = $0 },
                                              editRequest: editRequest,
                                              showHarnessSettings: source.opensSettings ? settings : nil, signIn: signIn,
                                              continueElsewhere: source.otherAccount == nil ? nil : continueElsewhere,
                                              otherAccount: source.otherAccount,
                                              switchError: source.switchError, movingAccount: source.movingAccount,
                                              unarchive: source.isArchived ? unarchive : nil, links: context.links,
                                              surface: context.surface)
    }

    private var editMessage: (@MainActor () -> Void)? {
        let actions = turn.actions
        guard (actions.editsTurnInComposer && actions.canEdit) || actions.editLatest != nil,
              context.editMessage != nil else { return nil }
        return { [weak self, memory] in
            if let end = memory.end ?? self { end.context.editMessage?(end.wholeTurn) }
        }
    }

    private func buttons(on item: ConversationItem) -> ConversationMessageButtons {
        let place = wholeTurn.place(of: item)
        return ConversationMessageButtons(
            copiesFullResponse: place.copiesFullResponse,
            forks: place.endsTurn && turn.actions.canFork && context.fork != nil,
            restoresFiles: place.isRequest && turn.actions.restoreFiles != nil && context.restoreFiles != nil)
    }

    private func views(of buttons: ConversationMessageButtons) -> [UIElement] {
        var views: [UIElement] = []
        if buttons.copiesFullResponse {
            let dialect = TranscriptMarkdownDialect(messagesOf: context.harness)
            views.append(ConversationStyle.copyButton(L10n.string("Copy full response")) { [memory] in
                memory.end?.wholeTurn.fullResponseText.map { dialect.copyText($0) }
            })
        }
        if buttons.forks {
            views.append(ConversationStyle.actionButton(L10n.string("Fork from here"),
                                                        glyph: ConversationStyle.Glyph.branch) { [memory] in
                if let end = memory.end { end.context.fork?(end.wholeTurn) }
            })
        }
        if buttons.restoresFiles {
            views.append(ConversationStyle.actionButton(L10n.string("Restore files…"),
                                                        glyph: ConversationStyle.Glyph.undo) { [weak self, memory] in
                (memory.end ?? self)?.context.restoreFiles?()
            })
        }
        return views
    }

    private func planCard(_ plan: ConversationPlan) -> UIElement {
        let stack = StackPanel()
        stack.spacing = 7
        stack.children.append(ConversationStyle.row([
            ConversationStyle.icon(ConversationStyle.Glyph.list, size: 11),
            ConversationStyle.text(L10n.string("Plan"), size: ConversationStyle.captionSize, tone: .secondary, semibold: true,
                                   selectable: false, wraps: false)
        ]))
        if let explanation = plan.explanation, !explanation.isEmpty {
            stack.children.append(ConversationStyle.prose(explanation, size: ConversationStyle.calloutSize, tone: .secondary))
        }
        for step in plan.steps { stack.children.append(Self.planStep(step)) }
        let frame = Border()
        frame.background = WindowsTheme.elevated.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(ConversationStyle.cardCornerRadius)
        frame.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        frame.child = stack
        try? AutomationProperties.setName(frame, L10n.string("Plan"))
        return frame
    }

    private static func planStep(_ step: ConversationPlan.Step) -> UIElement {
        let (glyph, color, opacity, state): (String, ThemeColor, Double, String) = switch step.status {
        case .completed: ("\u{EC61}", ConversationStyle.green.solid, 1, "Completed")
        case .inProgress: (ConversationStyle.Glyph.circleFill, WindowsTheme.accent, 1, "In progress")
        case .pending, .unknown: (ConversationStyle.Glyph.circle, WindowsTheme.secondaryText, 0.55, "Pending")
        }
        let icon = ConversationStyle.icon(glyph, size: 11, brush: color.brush)
        icon.minWidth = 14
        icon.opacity = opacity
        let words = ConversationStyle.prose(step.text, size: ConversationStyle.calloutSize)
        try? AutomationProperties.setItemStatus(words, L10n.string(state))
        return ConversationStyle.line(icon, words, spacing: 7)
    }

    private struct SentSource: Equatable {
        let item: ConversationItem
        let offersEdit: Bool
        let buttons: ConversationMessageButtons
        let opensSender: Bool
        let sender: TaskMessageSender?
    }

    private struct ErrorSource: Equatable {
        let error: ConversationTurnError
        let retries: Bool
        let draft: CodexComposerDraft?
        let otherAccount: String?
        let switchError: String?
        let movingAccount: String?
        let isArchived: Bool
        let opensSettings: Bool
        let asksToSignIn: Bool
        let isStarting: Bool
    }

    private struct FoldSource: Equatable {
        let title: String?
        let isOpen: Bool
        var isInset = false
        var canExpand = true
        var pictures: [String] = []
    }
}
