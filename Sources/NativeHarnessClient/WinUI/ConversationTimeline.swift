import Foundation
import Observation
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ConversationTimeline {
    let view = Grid()
    private let history = ScrollViewer()
    private let dock = ConversationRequestDock()
    private let answersFromComposer: Bool
    private let stack = StackPanel()
    private let turnsPanel = StackPanel()
    private let loadMore = Button()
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
    private var topLoading = TranscriptTopLoading()
    private var earlierKey: String?
    private var lastSeen: (offset: Double, height: Double, viewport: Double)?
    private var scrollsItself = false
    var retry: (@MainActor (String) -> Void)? { didSet { actionsChanged = true } }
    var signIn: HarnessSignIn?
    var workspaceURL: URL?
    var restoreRequest: (@MainActor (CodexComposerDraft) -> Void)?
    var editMessage: (@MainActor (ConversationTurn) -> Void)? { didSet { actionsChanged = true } }
    var fork: (@MainActor (ConversationTurn) -> Void)? { didSet { actionsChanged = true } }
    var restoreFiles: (@MainActor () -> Void)?
    var answerQuestion: (@MainActor (String, String) -> Void)? { didSet { actionsChanged = true } }
    var answerQuestionWhileWorking: (@MainActor (String, String) -> Void)? { didSet { actionsChanged = true } }
    var showHarnessSettings: (@MainActor () -> Void)?
    var links = ConversationLinks()
    private var placedLinks: ConversationLinks {
        var links = links
        links.workspace = workspaceURL
        links.pages.scroll = { [weak self] in self?.turnWheel($0) }
        links.pages.keepPlace = { [weak self] block, change in
            if let self { self.keepPlace(around: block, change) } else { change() }
        }
        links.webImages = webImages
        return links
    }
    var suggestions: TaskSuggestionActions? { didSet { actionsChanged = true } }
    var agents: ConversationAgentActions? { didSet { actionsChanged = true } }
    var connectorViews: ConnectorViewHost?
    private var webImages = TranscriptWebImages()
    private var actionsChanged = false
    private var wheel: (target: Double, turned: ContinuousClock.Instant)?
    var notices: TaskProviderNotices?
    var surface = PrivateFeedbackContext.Surface.localTask
    private var limitState: LimitState?
    private let findBar = ConversationFindBar()
    private var finds: [String: ConversationFindModel] = [:]
    private var find = ConversationFindModel()
    private var findGeneration = 0
    private var scrolledTo: ConversationFindScrollRequest?

    init(answersFromComposer: Bool = false) {
        self.answersFromComposer = answersFromComposer
        let transcriptRow = RowDefinition()
        transcriptRow.height = GridLength(value: 1, gridUnitType: .star)
        let dockRow = RowDefinition()
        dockRow.height = GridLength(value: 0, gridUnitType: .auto)
        view.rowDefinitions.append(transcriptRow)
        view.rowDefinitions.append(dockRow)
        view.children.append(history)
        try? Grid.setRow(dock.view, 1)
        view.children.append(dock.view)
        view.children.append(findBar.view)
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
        history.horizontalScrollBarVisibility = .disabled
        loadMore.content = L10n.string("Load more history")
        loadMore.visibility = .collapsed
        loadMore.horizontalAlignment = .center
        loadMore.click.addHandler { [weak self] _, _ in self?.showMore() }
        stack.children.append(loadMore)
        stack.children.append(turnsPanel)
        history.content = stack
        history.viewChanged.addHandler { [weak self] _, args in self?.scrolled(isMoving: args?.isIntermediate == true) }
        stack.pointerWheelChanged.addHandler { [weak self] _, _ in self?.topLoading.readerBeganScrolling() }
        followFind()
        CodeFont.shared.follow(self) { [weak self] in
            guard let self, let shown = self.shown else { return }
            self.actionsChanged = true
            self.show(shown.presentation, conversationID: self.conversationID, requestNote: shown.requestNote)
        }
    }

    func openFind(returnFocus: @escaping @MainActor () -> Void) -> Bool {
        guard conversationID != nil, let shown else { return false }
        find.open {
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
        let (query, active, scroll) = withObservationTracking {
            (find.result?.query, find.activeMatch, find.scrollRequest)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.findGeneration == current else { return }
                self.followFind()
            }
        }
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
              requestNote: String? = nil) {
        if conversationID != self.conversationID {
            self.conversationID = conversationID
            opensAtEnd = true
            window = ConversationTurnWindow()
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
            loadMore.visibility = .collapsed
            dock.show(nil, count: 0)
            let placeholder = placeholder ?? (presentation == nil ? nil : L10n.string("Start a conversation"))
            guard self.placeholder != placeholder || !order.isEmpty else { return }
            turnsPanel.children.clear()
            drawn = [:]
            order = []
            questionCards = [:]
            self.placeholder = placeholder
            if let placeholder {
                let label = ConversationStyle.text(placeholder, size: 13, tone: .secondary)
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
        let windowed = window.apply(to: presentation)
        let loadsMore = windowed.earlier != .none && (loadEarlier != nil || windowed.earlier.isLocal)
        loadMore.visibility = loadsMore ? .visible : .collapsed
        earlierKey = loadsMore ? "\(windowed.earlier)|\(windowed.turns.first?.id ?? "")" : nil
        draw(windowed, requestNote: requestNote)
        if find.isPresented { find.updateSource(.conversation(presentation)) }
    }

    private func fitColumn() {
        stack.width = min(WindowsTheme.contentWidth, max(0, view.actualWidth))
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
        guard now.viewport >= 60, topLoading.shouldLoad(offset: now.offset, userDriven: byReader, key: earlierKey)
        else { return }
        Task { @MainActor [weak self] in self?.showMore() }
    }

    private func scroll(to offset: Double, animated: Bool) {
        let target = min(offset, history.scrollableHeight)
        guard abs(target - history.verticalOffset) > 0.5 else { return }
        scrollsItself = true
        if (try? history.changeView(nil, target, nil, !animated)) != true { scrollsItself = false }
    }

    private func draw(_ presentation: ConversationPresentation, requestNote: String?) {
        let followsEnd = opensAtEnd || isAtEnd
        opensAtEnd = false
        let belowTop = history.scrollableHeight - history.verticalOffset
        let ids = presentation.turns.map(\.id)
        let earlierArrived = ids.first != order.first && !Set(ids).isDisjoint(with: order)
        let redrawsAll = requestNote != self.requestNote || actionsChanged
        self.requestNote = requestNote
        actionsChanged = false
        var context = turnContext(harness: presentation.harness)
        context.notices = notices
        context.limitCardEntryID = presentation.limitCardEntryID
        context.suggestions = suggestions
        context.agents = agents
        context.loadMoreItems = loadMoreItems
        context.links = placedLinks
        context.connectorViews = connectorViews
        context.surface = surface
        let limit = LimitState(context.notices, card: presentation.limitCardEntryID)
        let limitChanged = limit != limitState
        limitState = limit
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
                let limitRedraws = limitChanged && turn.id == presentation.turns.last?.id
                if redrawsAll || limitRedraws || !(turn.isUnchanged(from: element.turn) || turn == element.turn) {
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
        if ids.starts(with: order) {
            for id in ids.dropFirst(order.count) {
                if let element = next[id] { turnsPanel.children.append(element.view) }
            }
        } else {
            turnsPanel.keepChildren(ids.compactMap { next[$0]?.view }, shown: order.compactMap { drawn[$0]?.view })
        }
        drawn = next
        order = ids
        dock.show(front, count: pendingCount)
        if followsEnd {
            scrollToEnd()
        } else if earlierArrived {
            try? view.updateLayout()
            scroll(to: max(0, history.scrollableHeight - belowTop), animated: false)
        }
    }

    private func turnWheel(_ distance: Double) {
        let now = ContinuousClock.now
        let start = wheel.flatMap { now - $0.turned < .milliseconds(250) ? $0.target : nil } ?? history.verticalOffset
        let target = min(max(start + distance, 0), history.scrollableHeight)
        wheel = (target, now)
        _ = try? history.changeView(nil, target, nil, false)
    }

    private func keepPlace(around block: FrameworkElement, _ change: @MainActor () -> Void) {
        let followsEnd = isAtEnd, belowTop = history.scrollableHeight - history.verticalOffset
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
        history.verticalOffset >= history.scrollableHeight - 48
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
            retry: retry, signIn: signIn, restoreRequest: restoreRequest, editMessage: editMessage,
            fork: fork, restoreFiles: restoreFiles,
            answerQuestion: answerQuestion, answerQuestionWhileWorking: answerQuestionWhileWorking,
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
        let key = turn.id + "\n" + request.id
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
}

private struct LimitState: Equatable {
    let card: UUID?
    let canContinue: Bool
    let autoContinueResetsAt: Date?
    let switchError: String?

    init(_ notices: TaskProviderNotices?, card: UUID?) {
        self.card = card
        canContinue = notices?.canContinue == true
        autoContinueResetsAt = notices?.autoContinueResetsAt
        switchError = notices?.switchError
    }
}

private extension ConversationEarlierTurns {
    var isLocal: Bool {
        if case .local = self { return true }
        return false
    }
}
