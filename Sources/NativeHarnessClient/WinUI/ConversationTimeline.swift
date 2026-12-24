import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConversationTimeline {
    let view = Grid()
    private let history = ScrollViewer()
    private let historyArea: FrameworkElement
    private let dock = ConversationRequestDock()
    private let answersFromComposer: Bool
    private let stack = StackPanel()
    private let turnsPanel = StackPanel()
    private var window = ConversationTurnWindow()
    private var conversationID: String?
    private var shown: (presentation: ConversationPresentation, requestNote: String?)?
    private var drawn: [String: ConversationTurnElement] = [:]
    private var order: [String] = []
    private var placeholder: String?
    private var opensAtEnd = false
    private var cards: [String: RequestCard] = [:]
    private var questionCards: [String: CodexQuestionCard] = [:]
    private var requestNote: String?
    var respond: ((ConversationRequest, ConversationRequestResponse) -> Void)?
    var confirmAnswer: (@MainActor (ConversationRequest, ConversationRequestResponse) async -> Bool)?
    var loadEarlier: (() -> Void)?
    var loadMoreItems: (@MainActor (String) -> Void)? { didSet { actionsChanged = true } }
    var loadLineDetail: (@MainActor (String) -> Void)?
    private var topLoading = TranscriptTopLoading()
    private var earlierKey: String?
    private var lastSeen: (offset: Double, height: Double, viewport: Double)?
    private var scrollsItself = false
    var retry: (@MainActor (String) -> Void)? { didSet { actionsChanged = true } }
    var signIn: ConversationSignInDoor?
    var workspaceURL: URL?
    var restoreRequest: (@MainActor (CodexComposerDraft) -> Void)?
    var editMessage: (@MainActor (ConversationTurn) -> Void)? { didSet { actionsChanged = true } }
    var fork: (@MainActor (ConversationTurn) -> Void)? { didSet { actionsChanged = true } }
    var restoreFiles: (@MainActor () -> Void)? { didSet { actionsChanged = true } }
    var answerQuestion: (@MainActor (String, String) -> Void)? { didSet { actionsChanged = true } }
    var answerQuestionWhileWorking: (@MainActor (String, String) -> Void)? { didSet { actionsChanged = true } }
    var implementPlan: (@MainActor (String, String) -> Void)? { didSet { actionsChanged = true } }
    var startsTurns = true
    var offersRetry = true
    private var drawnOffers = [true, true]
    var showHarnessSettings: (@MainActor () -> Void)?
    var links = ConversationLinks() { didSet { if links.doors != oldValue.doors { actionsChanged = true } } }
    private var placedLinks: ConversationLinks {
        var links = links
        links.workspace = workspaceURL
        links.pages.scroll = { [weak self] in self?.wheel.turn($0) }
        links.pages.keepPlace = { [weak self] block, change in
            if let self { self.keepPlace(around: block, change) } else { change() }
        }
        links.webImages = webImages
        return links
    }
    var suggestions: TaskSuggestionActions? { didSet { actionsChanged = true } }
    var agents: ConversationAgentActions? { didSet { actionsChanged = true } }
    var shellRun: (@MainActor (UUID) -> ClaudeShellCommandRun?)?
    var connectorViews: ConnectorViewHost?
    private var webImages = TranscriptWebImages()
    private var actionsChanged = false
    private lazy var wheel = PageWheel(history)
    var notices: TaskProviderNotices?
    var paymentRefusal: PaymentRefusal?
    var chooseLimitAccount: (@MainActor () -> Void)?
    var surface = PrivateFeedbackContext.Surface.localTask
    private var limitState: LimitState?
    private let findBar = ConversationFindBar()
    private var finds: [String: ConversationFindModel] = [:]
    private var find = ConversationFindModel()
    private var findGeneration = 0
    private let selection: ConversationTextSelection
    private static let longestSearch = 500
    let findDoor = ConversationFindDoor()
    private var scrolledTo: ConversationFindScrollRequest?
    private let marks = ConversationTurnMarks()
    private let latest = ConversationLatestButton()
    private let planDock = ConversationPlanDock()
    private lazy var covered = CoveredColumn(in: view, under: [historyArea, marks.view, latest.view])
    var cover: Double {
        get { covered.width }
        set { covered.width = newValue }
    }
    private var chosenTurn: String?
    private var returnsTo: ConversationPlaces.Place?
    private var rest = ConversationEndRest()
    private var lastPress: ContinuousClock.Instant?
    private var held: HeldLine?
    private var wrapWidth: Double = 0
    var historySelection: CodexHistorySearchSelection?
    var threadID: String?
    private var news = ConversationNews()
    private var shownHistory: [String: CodexHistorySearchSelection] = [:]
    private var dockedPlanTurnID: String?
    var docksPlan = false

    init(answersFromComposer: Bool = false, fadesTop: Bool = false) {
        self.answersFromComposer = answersFromComposer
        selection = ConversationTextSelection(in: stack, scrolledBy: history)
        history.content = stack
        historyArea = fadesTop ? EdgeFade.area(history, [.top], length: 16) : history
        let transcriptRow = RowDefinition()
        transcriptRow.height = GridLength(value: 1, gridUnitType: .star)
        let dockRow = RowDefinition()
        dockRow.height = GridLength(value: 0, gridUnitType: .auto)
        view.rowDefinitions.append(transcriptRow)
        view.rowDefinitions.append(dockRow)
        view.children.append(historyArea)
        try? Grid.setRow(dock.view, 1)
        view.children.append(dock.view)
        try? Grid.setRow(planDock.view, 1)
        view.children.append(planDock.view)
        view.children.append(marks.view)
        view.children.append(latest.view)
        latest.onPress = { [weak self] in self?.showLatest() }
        marks.onMore = { [weak self] in self?.showMore() }
        marks.onChoose = { [weak self] in self?.show(turn: $0) }
        view.children.append(findBar.view)
        findDoor.close = { [weak self] in _ = self?.find.close() }
        stack.spacing = ConversationStyle.turnSpacing
        stack.padding = Thickness(left: WindowsTheme.conversationInset, top: ConversationStyle.topPadding,
                                  right: WindowsTheme.conversationInset, bottom: ConversationStyle.bottomPadding)
        stack.horizontalAlignment = .center
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.fitColumn()
            self.dock.fit(height: self.view.actualHeight)
        }
        turnsPanel.spacing = ConversationStyle.turnSpacing
        turnsPanel.sizeChanged.addHandler { [weak self] _, _ in self?.contentResized() }
        history.sizeChanged.addHandler { [weak self] _, _ in self?.keepEnd() }
        history.horizontalScrollBarVisibility = .disabled
        stack.children.append(turnsPanel)
        history.viewChanged.addHandler { [weak self] _, args in self?.scrolled(isMoving: args?.isIntermediate == true) }
        stack.pointerWheelChanged.addHandler { [weak self] _, _ in
            self?.topLoading.readerBeganScrolling()
            self?.scrollsItself = false
        }
        stack.tapped.addHandler { [weak self] _, _ in self?.lastPress = .now }
        stack.previewKeyDown.addHandler { [weak self] _, args in self?.pressed(args?.key) }
        stack.previewKeyUp.addHandler { [weak self] _, args in self?.pressed(args?.key) }
        selection.texts = { [weak self] in
            guard let self else { return [] }
            return self.order.flatMap { self.drawn[$0]?.texts ?? [] }
        }
        followFind()
        CodeFont.shared.follow(self) { [weak self] in
            guard let self, let shown = self.shown else { return }
            self.actionsChanged = true
            self.show(shown.presentation, conversationID: self.conversationID, requestNote: shown.requestNote)
        }
    }

    func openFind(returnFocus: @escaping @MainActor () -> Void) -> Bool {
        guard conversationID != nil, let shown else { return false }
        let words = selection.words
        find.open(selection: words.utf16.count <= Self.longestSearch ? words : nil) {
            returnFocus()
            return true
        }
        find.updateSource(.conversation(shown.presentation))
        return true
    }

    func findNext(backward: Bool) -> Bool {
        guard find.isPresented else { return false }
        if backward { find.previous() } else { find.next() }
        return true
    }

    private func useFind(of conversationID: String?) {
        find = conversationID.map { id in
            let find = finds[id] ?? ConversationFindModel()
            finds[id] = find
            return find
        } ?? ConversationFindModel()
        followFind()
    }

    private func followFind() {
        findBar.show(find)
        findGeneration += 1
        let current = findGeneration
        let (isOpen, query, active, scroll) = withObservationTracking {
            (find.isPresented, find.result?.query, find.activeMatch, find.scrollRequest)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.findGeneration == current else { return }
                self.followFind()
            }
        }
        findDoor.show(isOpen: isOpen)
        for element in drawn.values { element.mark(query, active: active) }
        guard scroll != scrolledTo else { return }
        scrolledTo = scroll
        if let active { show(active) }
    }

    func show(call callID: String) -> Bool {
        guard let turnID = shown?.presentation.turnID(holding: callID), let element = element(of: turnID) else { return false }
        try? view.updateLayout()
        guard let top = try? element.view.transformToVisual(stack)?.transformPoint(Point(x: 0, y: 0)).y else { return false }
        scroll(to: max(0, Double(top) - ConversationStyle.topPadding), animated: false)
        try? view.updateLayout()
        return true
    }

    private func element(of turnID: String) -> ConversationTurnElement? {
        guard let shown else { return nil }
        returnsTo = nil
        while window.hides(turnID, in: shown.presentation) { window = window.widened() }
        if drawn[turnID] == nil {
            show(shown.presentation, conversationID: conversationID, requestNote: shown.requestNote)
        }
        return drawn[turnID]
    }

    private func show(_ match: ConversationFindMatch) {
        guard let element = element(of: match.scrollID) else { return }
        let place = element.place(of: match)
        try? view.updateLayout()
        let target: FrameworkElement = place?.block ?? element.view
        let inside = Point(x: 0, y: Float(target.actualHeight * (place?.fraction ?? 0)))
        guard let top = try? target.transformToVisual(stack)?.transformPoint(inside).y else { return }
        scroll(to: max(0, Double(top) - history.viewportHeight / 2), animated: true)
    }

    func show(_ presentation: ConversationPresentation?, conversationID: String?, placeholder: String? = nil,
              isLoading: Bool = false, requestNote: String? = nil) {
        if conversationID != self.conversationID {
            rememberPlace()
            self.conversationID = conversationID
            opensAtEnd = true
            news = ConversationNews()
            chosenTurn = nil
            returnsTo = conversationID.flatMap(ConversationPlaces.shared.place)
            planDock.show(nil, of: nil)
            window = ConversationTurnWindow()
            selection.forget()
            dock.show(nil, count: 0)
            self.placeholder = nil
            turnsPanel.children.clear()
            drawn = [:]
            order = []
            cards = [:]
            questionCards = [:]
            useFind(of: conversationID)
            topLoading = TranscriptTopLoading()
            webImages = TranscriptWebImages()
            lastSeen = nil
        }
        guard let presentation, !presentation.turns.isEmpty else {
            shown = nil
            dock.show(nil, count: 0)
            planDock.show(nil, of: nil)
            marks.show([], hasMore: false)
            latest.isShown = false
            let placeholder = isLoading ? L10n.string("Loading conversation")
                : placeholder ?? (presentation == nil ? nil : L10n.string("Start a conversation"))
            guard self.placeholder != placeholder || !order.isEmpty else { return }
            turnsPanel.children.clear()
            drawn = [:]
            order = []
            questionCards = [:]
            self.placeholder = placeholder
            if let placeholder {
                let label: FrameworkElement = isLoading ? ConversationStyle.spinner(size: 16)
                    : ConversationStyle.text(placeholder, size: 13, tone: .secondary)
                if isLoading { try? AutomationProperties.setName(label, placeholder) }
                label.horizontalAlignment = .center
                label.margin = Thickness(left: 0, top: 96 - ConversationStyle.topPadding, right: 0, bottom: 0)
                turnsPanel.children.append(label)
            }
            return
        }
        if self.placeholder != nil || order.isEmpty {
            turnsPanel.children.clear()
            self.placeholder = nil
        }
        shown = (presentation, requestNote)
        held = nil
        let windowed = window.apply(to: presentation)
        let loadsMore = windowed.earlier != .none && (loadEarlier != nil || windowed.earlier.isLocal)
        earlierKey = loadsMore ? "\(windowed.earlier)|\(windowed.turns.first?.id ?? "")" : nil
        marks.show(windowed.turns.map(ConversationTurnMarks.Mark.init), hasMore: loadsMore)
        if news.arrived(in: presentation, threadID: threadID) {
            opensAtEnd = true
            chosenTurn = nil
            returnsTo = nil
        }
        draw(windowed, requestNote: requestNote)
        if find.isPresented { find.updateSource(.conversation(presentation)) }
        let keepsPlace = returnsTo != nil
        returnToPlace(in: presentation)
        if !showHistoryMatch(in: presentation, keepsPlace: keepsPlace) { followPlace(byReader: false) }
    }

    private func showHistoryMatch(in presentation: ConversationPresentation, keepsPlace: Bool) -> Bool {
        guard let historySelection, let conversationID else { return false }
        let isSought = ConversationPlaces.shared.takesSoughtMatch(of: conversationID)
        guard isSought || shownHistory[conversationID] != historySelection else { return false }
        let keepsPlace = keepsPlace && !isSought
        shownHistory[conversationID] = historySelection
        guard !keepsPlace, let turnID = presentation.firstHistoryMatch else { return false }
        show(turn: turnID, animated: false)
        try? view.updateLayout()
        return true
    }

    private func top(of turnID: String) -> Double? {
        drawn[turnID].flatMap { top(of: $0.view) }
    }

    private func top(of block: FrameworkElement) -> Double? {
        (try? block.transformToVisual(stack)?.transformPoint(Point(x: 0, y: 0)).y).map(Double.init)
    }

    private var turnInView: String? {
        let line = history.verticalOffset + ConversationStyle.topPadding + 8
        var low = 0, high = order.count
        while low < high {
            let middle = (low + high) / 2
            guard let top = top(of: order[middle]) else { return nil }
            if top <= line { low = middle + 1 } else { high = middle }
        }
        return order.isEmpty ? nil : order[max(0, low - 1)]
    }

    private struct HeldLine {
        let block: FrameworkElement
        let height: Double
        let into: Double

        func place(in now: Double) -> Double { into < height ? into * now / height : now + into - height }
    }

    private var lineInView: HeldLine? {
        guard let row = turnInView, let element = drawn[row] else { return nil }
        let line = history.verticalOffset + ConversationStyle.topPadding
        func held(_ blocks: [FrameworkElement]) -> HeldLine? {
            last(of: blocks, above: line).map {
                HeldLine(block: $0.block, height: $0.block.actualHeight, into: line - $0.top)
            }
        }
        if let words = held(element.textBlocks), words.into < words.height { return words }
        return held(element.blocks)
    }

    private func last(of blocks: [FrameworkElement], above line: Double) -> (block: FrameworkElement, top: Double)? {
        var low = 0, high = blocks.count
        var found: (block: FrameworkElement, top: Double)?
        while low < high {
            let middle = (low + high) / 2
            guard let top = top(of: blocks[middle]) else { return nil }
            if top <= line {
                low = middle + 1
                found = (blocks[middle], top)
            } else {
                high = middle
            }
        }
        return found
    }

    private func scroll(to line: HeldLine, at top: Double) {
        scroll(to: max(0, top + line.place(in: line.block.actualHeight) - ConversationStyle.topPadding), animated: false)
    }

    private func pressed(_ key: VirtualKey?) {
        if key == .enter || key == .space { lastPress = .now }
    }

    private var wasJustPressed: Bool { lastPress.map { $0.duration(to: .now) < .milliseconds(300) } ?? false }

    private func contentResized() {
        let width = turnsPanel.actualWidth, isWrappedAnew = width != wrapWidth
        wrapWidth = width
        if isWrappedAnew {
            if let held, !rest.isResting, let top = top(of: held.block) {
                scroll(to: held, at: top)
                self.held = held
            }
        } else if wasJustPressed {
            rest.stands(at: history.verticalOffset, of: history.scrollableHeight, byReader: true)
        }
        keepEnd()
    }

    private func keepEnd() {
        if rest.isResting, returnsTo == nil { scroll(to: history.scrollableHeight, animated: false) }
        followPlace(byReader: false)
    }

    private func followPlace(byReader: Bool) {
        if byReader || !scrollsItself {
            rest.stands(at: history.verticalOffset, of: history.scrollableHeight, byReader: byReader)
        }
        let isAtEnd = isAtEnd || (rest.isResting && returnsTo == nil)
        latest.isShown = shown != nil && !isAtEnd && history.viewportHeight >= 60
        if byReader { chosenTurn = nil }
        marks.focus(on: chosenTurn ?? (isAtEnd ? order.last : turnInView))
    }

    private func rememberPlace() {
        guard let conversationID, shown != nil, !order.isEmpty, returnsTo == nil else { return }
        guard !rest.isResting, let turn = turnInView, let top = top(of: turn) else {
            ConversationPlaces.shared.forget(conversationID)
            return
        }
        ConversationPlaces.shared.keep(.init(turnID: turn, offset: history.verticalOffset - top), of: conversationID)
    }

    private func returnToPlace(in presentation: ConversationPresentation) {
        guard let place = returnsTo, presentation.turns.contains(where: { $0.id == place.turnID }) else { return }
        returnsTo = nil
        guard element(of: place.turnID) != nil else { return }
        try? view.updateLayout()
        guard let top = top(of: place.turnID) else { return }
        scroll(to: max(0, top + place.offset), animated: false)
        try? view.updateLayout()
    }

    private func show(turn turnID: String, animated: Bool = true) {
        returnsTo = nil
        chosenTurn = turnID
        guard element(of: turnID) != nil else { return }
        try? view.updateLayout()
        guard let top = top(of: turnID) else { return }
        scroll(to: max(0, top - ConversationStyle.topPadding), animated: animated)
    }

    private func showLatest() {
        returnsTo = nil
        chosenTurn = nil
        if let shown, !find.isPresented, window != ConversationTurnWindow() {
            window = ConversationTurnWindow()
            show(shown.presentation, conversationID: conversationID, requestNote: shown.requestNote)
        }
        try? view.updateLayout()
        scroll(to: history.scrollableHeight, animated: true)
    }

    private func fitColumn() {
        let width = min(WindowsTheme.contentWidth, max(0, view.actualWidth))
        guard width != stack.width else { return }
        if held == nil, !rest.isResting, returnsTo == nil { held = lineInView }
        stack.width = width
    }

    private func showMore() {
        guard let shown else { return }
        if window.apply(to: shown.presentation).earlier.isLocal {
            window = window.widened()
            show(shown.presentation, conversationID: conversationID, requestNote: shown.requestNote)
        } else {
            window = ConversationTurnWindow(turnCount: max(window.turnCount, shown.presentation.turns.count)
                                                + ConversationTurnWindow.step)
            loadEarlier?()
        }
    }

    private func scrolled(isMoving: Bool) {
        let now = (offset: history.verticalOffset, height: history.extentHeight, viewport: history.viewportHeight)
        let moved = lastSeen.map {
            $0.height == now.height && $0.viewport == now.viewport && abs($0.offset - now.offset) > 1
        } ?? false
        lastSeen = now
        let byReader = moved && !scrollsItself
        if !isMoving { scrollsItself = false }
        if byReader {
            returnsTo = nil
            held = nil
        }
        followPlace(byReader: byReader)
        guard now.viewport >= 60, topLoading.shouldLoad(offset: now.offset, userDriven: byReader, key: earlierKey)
        else { return }
        Task { @MainActor [weak self] in self?.showMore() }
    }

    private func scroll(to offset: Double, animated: Bool) {
        held = nil
        let target = min(offset, history.scrollableHeight)
        rest.scrolls(to: target, of: history.scrollableHeight)
        guard abs(target - history.verticalOffset) > 0.5 else { return }
        scrollsItself = true
        if (try? history.changeView(nil, target, nil, !animated)) != true { scrollsItself = false }
    }

    private func draw(_ presentation: ConversationPresentation, requestNote: String?) {
        let followsEnd = opensAtEnd || rest.isResting
        opensAtEnd = false
        let belowTop = history.scrollableHeight - history.verticalOffset
        var listed = Set<String>()
        let ids = presentation.turns.map(\.id).filter { listed.insert($0).inserted }
        let earlierArrived = ids.first != order.first && !Set(ids).isDisjoint(with: order)
        let redrawsAll = requestNote != self.requestNote || actionsChanged
        self.requestNote = requestNote
        actionsChanged = false
        var context = turnContext(harness: presentation.harness)
        context.notices = notices
        context.limitCardEntryID = presentation.limitCardEntryID
        context.chooseLimitAccount = chooseLimitAccount
        context.suggestions = suggestions
        context.agents = agents
        context.shellRun = shellRun
        context.keepEnd = { [weak self] change in
            let followsEnd = self?.isAtEnd == true
            change()
            if followsEnd { self?.scrollToEnd() }
        }
        context.loadMoreItems = loadMoreItems
        context.loadLineDetail = loadLineDetail
        context.links = placedLinks
        context.answers = ConversationPlaces.shared.answers(of: conversationID)
        context.selection = selection
        context.connectorViews = connectorViews
        context.surface = surface
        let plan = docksPlan ? presentation.composerPlan(hasWaitingRequest: presentation.turns.contains { !$0.requests.isEmpty }) : nil
        let planTurnID = plan == nil ? nil : presentation.turns.last?.id
        let undocked = planTurnID == dockedPlanTurnID ? [] : [planTurnID, dockedPlanTurnID].compactMap(\.self)
        dockedPlanTurnID = planTurnID
        context.dockedPlanTurnID = planTurnID
        planDock.show(plan, of: planTurnID)
        let limit = LimitState(context.notices, card: presentation.limitCardEntryID, refusal: paymentRefusal)
        let limitChanged = limit != limitState
        limitState = limit
        let offers = [startsTurns, offersRetry]
        let latestChanged = limitChanged || offers != drawnOffers
        drawnOffers = offers
        var next: [String: ConversationTurnElement] = [:]
        var activeQuestionKeys = Set<String>()
        var front: RequestCard?
        var pendingCount = 0
        for turn in presentation.turns {
            if let answered = turn.actions.answeredQuestions {
                activeQuestionKeys.insert(Self.questionCardKey(for: turn, questions: answered.questions, isAnswered: true))
            }
            let waiting = CodexQuestionSkips.shared.unskipped(turn.actions.questionsToAnswer)
            if !waiting.isEmpty && (!turn.status.isTerminal || turn.actions.answeredQuestions == nil) {
                activeQuestionKeys.insert(Self.questionCardKey(for: turn, questions: waiting, isAnswered: false))
            }
            if front == nil, let first = turn.requests.first {
                front = card(for: first, in: turn, composerKeys: answersFromComposer ? ComposerSendKeys.shared.choice.keys : nil)
            }
            pendingCount += turn.requests.count
            if let element = drawn[turn.id] {
                let latestRedraws = latestChanged && turn.id == presentation.turns.last?.id
                let isSame = turn.isUnchanged(from: element.turn) || turn == element.turn
                if redrawsAll || latestRedraws || undocked.contains(turn.id) || !isSame {
                    element.update(turn, context: context)
                }
                next[turn.id] = element
            } else {
                let element = ConversationTurnElement(turn: turn, context: context)
                if let query = find.result?.query { element.mark(query, active: find.activeMatch) }
                next[turn.id] = element
            }
        }
        questionCards = questionCards.filter { activeQuestionKeys.contains($0.key) }
        if !cards.isEmpty {
            let asked = Set(presentation.turns.flatMap { turn in turn.allRequests.map { Self.cardKey(for: $0, in: turn) } })
            cards = cards.filter { asked.contains($0.key) }
        }
        if ids.starts(with: order) {
            for id in ids.dropFirst(order.count) {
                if let element = next[id] { turnsPanel.children.append(element.view) }
            }
        } else {
            turnsPanel.keepChildren(ids.compactMap { next[$0]?.view }, shown: order.compactMap { drawn[$0]?.view })
        }
        drawn = next
        order = ids
        selection.contentChanged()
        dock.show(front, count: pendingCount)
        if followsEnd {
            scrollToEnd()
        } else if earlierArrived {
            try? view.updateLayout()
            scroll(to: max(0, history.scrollableHeight - belowTop), animated: false)
        }
    }

    private func keepPlace(around block: FrameworkElement, _ change: @MainActor () -> Void) {
        let followsEnd = rest.isResting && returnsTo == nil, belowTop = history.scrollableHeight - history.verticalOffset
        let bottom = try? block.transformToVisual(history)?.transformPoint(Point(x: 0, y: Float(block.actualHeight))).y
        change()
        if followsEnd {
            scrollToEnd()
        } else if let bottom, bottom <= 0 {
            try? view.updateLayout()
            scroll(to: max(0, history.scrollableHeight - belowTop), animated: false)
        } else {
            return
        }
        try? view.updateLayout()
    }

    private func scrollToEnd() {
        try? view.updateLayout()
        scroll(to: history.scrollableHeight, animated: false)
    }

    private var isAtEnd: Bool {
        ConversationEndRest.isAtEnd(history.verticalOffset, of: history.scrollableHeight)
    }

    private func turnContext(harness: HarnessKind) -> ConversationTurnContext {
        ConversationTurnContext(
            harness: harness, workspaceURL: workspaceURL,
            card: { [weak self] request, turn in
                self?.card(for: request, in: turn) ?? RequestCard(request: request, respond: nil, note: nil)
            },
            questionCard: { [weak self] turn, questions, answers, onAnswer in
                self?.questionCard(for: turn, questions: questions, answers: answers, onAnswer: onAnswer)
                    ?? CodexQuestionCard(questions: questions, answers: answers, onAnswer: onAnswer)
            },
            retry: offersRetry ? retry : nil, signIn: signIn, restoreRequest: restoreRequest, editMessage: editMessage,
            fork: fork, restoreFiles: restoreFiles,
            answerQuestion: startsTurns ? answerQuestion : nil, answerQuestionWhileWorking: answerQuestionWhileWorking,
            implementPlan: startsTurns ? implementPlan : nil,
            showHarnessSettings: showHarnessSettings
        )
    }

    private func questionCard(for turn: ConversationTurn, questions: [CodexAsyncQuestion],
                              answers: [String: ConversationQuestionAnswer]?,
                              onAnswer: (@MainActor (String) -> Void)?) -> CodexQuestionCard {
        let key = Self.questionCardKey(for: turn, questions: questions, isAnswered: answers != nil)
        if let card = questionCards[key] {
            card.update(questions: questions, answers: answers, onAnswer: onAnswer)
            return card
        }
        let card = CodexQuestionCard(questions: questions, answers: answers, onAnswer: onAnswer)
        questionCards[key] = card
        return card
    }

    private static func questionCardKey(for turn: ConversationTurn, questions: [CodexAsyncQuestion],
                                        isAnswered: Bool) -> String {
        "\(turn.id)\n\(isAnswered ? "answered" : "pending")\n\(questions.map(\.itemID).joined(separator: ","))"
    }

    private func card(for request: ConversationRequest, in turn: ConversationTurn,
                      composerKeys: SendShortcut? = nil) -> RequestCard {
        let key = Self.cardKey(for: request, in: turn)
        if let card = cards[key] {
            card.update(request, respond: respond, note: requestNote, composerKeys: composerKeys)
            card.confirm = confirmAnswer
            return card
        }
        let card = RequestCard(request: request, respond: respond, note: requestNote, workspaceURL: workspaceURL, links: placedLinks,
                               composerKeys: composerKeys)
        card.confirm = confirmAnswer
        cards[key] = card
        return card
    }

    private static func cardKey(for request: ConversationRequest, in turn: ConversationTurn) -> String {
        turn.id + "\n" + request.id
    }
}

struct ConversationEndRest: Equatable {
    private(set) var isResting = true

    static func isAtEnd(_ offset: Double, of height: Double) -> Bool { offset >= height - 48 }

    mutating func scrolls(to offset: Double, of height: Double) {
        isResting = Self.isAtEnd(offset, of: height)
    }

    mutating func stands(at offset: Double, of height: Double, byReader: Bool) {
        let isAtEnd = Self.isAtEnd(offset, of: height)
        if byReader || isAtEnd { isResting = isAtEnd }
    }
}

private extension ConversationTurn {
    var allRequests: [ConversationRequest] {
        requests + [prompt, notices, work, answers].joined().compactMap { item in
            if case let .request(request) = item.kind { request } else { nil }
        }
    }
}

struct LimitState: Equatable {
    let card: UUID?
    let canContinue: Bool
    let offersAccounts: Bool
    let autoContinueResetsAt: Date?
    let switchError: String?
    let isArchived: Bool
    let refusal: PaymentRefusal?

    @MainActor
    init(_ notices: TaskProviderNotices?, card: UUID?, refusal: PaymentRefusal?) {
        self.card = card
        self.refusal = refusal
        canContinue = notices?.canContinue == true
        offersAccounts = card != nil && canContinue && notices?.accounts()?.others.isEmpty == false
        autoContinueResetsAt = notices?.autoContinueResetsAt
        switchError = notices?.switchError
        isArchived = notices?.unarchive != nil
    }
}

private extension ConversationEarlierTurns {
    var isLocal: Bool {
        if case .local = self { return true }
        return false
    }
}
