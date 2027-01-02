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
    private var rowCache = ConversationTurnRowCache()
    private var rows: ConversationTurnRows?
    private var memories: [String: ConversationTurnMemory] = [:]
    private var hidesRows = false
    private var releasesRows = false
    private var drawn: [String: ConversationTurnElement] = [:]
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            for element in drawn.values { element.isPaused = isPaused }
            if isPaused { stopSlices() } else { drawSlices() }
            followSenders()
        }
    }
    private var order: [String] = []
    private var placeholder: String?
    private var opensAtEnd = false
    private var opening = ConversationOpening() {
        didSet { if opening.isCut != oldValue.isCut { hold.follow(end: !opening.isCut) } }
    }
    private var hasLeapt = false
    private var openingRows: [String] = []
    private var slices: Task<Void, Never>?
    private var isPlacing = false
    private var bringsOlder = false
    private var times: ConversationOpeningTimes?
    var pressed: ContinuousClock.Instant?
    private var cards: [String: RequestCard] = [:]
    private var questionCards: [String: CodexQuestionCard] = [:]
    private var writtenCards: [String: CodexQuestionCard] = [:]
    private var requestNote: String?
    var respond: ((ConversationRequest, ConversationRequestResponse) -> Void)?
    var takesDenialReasons = false
    var proceedWithPlan: (@MainActor (ConversationRequest, String) -> Void)?
    private let requestLook = RequestLook.current
    private let planLook = RequestLook.plan
    var confirmAnswer: (@MainActor (ConversationRequest, ConversationRequestResponse) async -> Bool)?
    var answerIsTaken: (@MainActor (ConversationRequest) async -> Bool)?
    var stillAsks: (@MainActor (_ conversationID: String, _ byRequest: Bool) -> Bool)?
    var loadEarlier: (() -> Void)?
    var loadMoreItems: (@MainActor (String) -> Void)? { didSet { actionsChanged = true } }
    var loadLineDetail: (@MainActor (String) -> Void)?
    private var topLoading = TranscriptTopLoading()
    private var earlierKey: String?
    var loadsAhead = false
    var isLoadingEarlier = false
    private let earlierRing = ConversationStyle.spinner(size: 14)
    var retry: (@MainActor (String) -> Void)? { didSet { actionsChanged = true } }
    var signIn: ConversationSignInDoor?
    var workspaceURL: URL? { didSet { if workspaceURL != oldValue { actionsChanged = true } } }
    var restoreRequest: (@MainActor (CodexComposerDraft) -> Void)?
    var editMessage: (@MainActor (ConversationTurn) -> Void)? { didSet { actionsChanged = true } }
    var fork: (@MainActor (ConversationTurn) -> Void)? { didSet { actionsChanged = true } }
    var restoreFiles: (@MainActor () -> Void)? { didSet { actionsChanged = true } }
    var answerQuestion: (@MainActor (String, String) -> Void)? { didSet { actionsChanged = true } }
    var answerQuestionWhileWorking: (@MainActor (String, String) -> Void)? { didSet { actionsChanged = true } }
    var answerWrittenQuestion: (@MainActor (String) -> Void)? { didSet { actionsChanged = true } }
    var implementPlan: (@MainActor (String, String) -> Void)? { didSet { actionsChanged = true } }
    var switches: [HarnessSwitchMark] = []
    var placedSwitches: [String: HarnessSwitchMark] = [:]
    var codexTurnIDs: (() -> Set<String>)?
    var openHandoff: (@MainActor (HarnessSwitchMark) -> Void)?
    var startsTurns = true
    var isKept = false
    var offersRetry = true
    var isStartingTurn = false
    var nextStepsWait: String? {
        didSet { if nextStepsWait != oldValue { for card in questionCards.values { card.wait = nextStepsWait } } }
    }
    private var drawnOffers = [true, true, false, false]
    private var drawnSkips: Set<String> = []
    var showHarnessSettings: (@MainActor () -> Void)?
    var links = ConversationLinks() { didSet { if links.doors != oldValue.doors { actionsChanged = true } } }
    private var placedLinks: ConversationLinks {
        var links = links
        links.workspace = workspaceURL
        links.pages.scroll = { [weak self] in
            self?.finishOpening()
            self?.wheel.turn($0)
        }
        links.pages.conversation = { [weak self] in self?.conversationID }
        links.pages.comesBack = { [weak self] in self.map { $0.isKept || $0.view.isLoaded } == true }
        links.pages.keepPlace = { [weak self] _, change in
            if let self { self.keepPlace(change) } else { change() }
        }
        links.webImages = webImages
        return links
    }
    var suggestions: TaskSuggestionActions? { didSet { actionsChanged = true } }
    var senders: TaskMessageSenderLookup?
    private var sendersGeneration = 0
    var agents: ConversationAgentActions? { didSet { actionsChanged = true } }
    var shellRun: (@MainActor (UUID) -> ClaudeShellCommandRun?)?
    var connectorViews: ConnectorViewHost?
    private var webImages = TranscriptWebImages()
    private var actionsChanged = false
    private lazy var wheel = PageWheel(history)
    var notices: TaskProviderNotices?
    var paymentRefusal: PaymentRefusal?
    var chooseLimitAccount: (@MainActor () -> Void)?
    var chooseOtherHarness: (@MainActor () -> Void)? { didSet { actionsChanged = true } }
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
    private let marks = NewDesign.shows(.messageMarks) ? nil : ConversationTurnMarks()
    private let finding = NewDesign.shows(.messageMarks) ? ConversationMarks() : nil
    var pinsMessage = true
    private var keyboardPlace: ClosedRange<Double>?
    private var clearance: Double { finding == nil ? ConversationStyle.topPadding : ConversationPinnedMessage.clearance }
    private let latest = ConversationLatestButton()
    private let planDock = ConversationPlanDock()
    private lazy var covered = CoveredColumn(in: view, under: [historyArea, latest.view, earlierRing] + markParts)
    private var markParts: [FrameworkElement] { [marks?.view, finding?.pinned.view, finding?.rail.view].compactMap { $0 } }
    var cover: Double {
        get { covered.width }
        set { covered.width = newValue }
    }
    private var chosenTurn: String?
    private var returnsTo: ConversationPlaces.Place?
    private var leftAt: ConversationPlaces.Place?
    var reading: (position: TranscriptReadingPosition, earlier: TranscriptReadingPosition?)?
    private var startedReading: TranscriptReadingPosition?
    private lazy var hold = PageHold<HeldLine>(history, followsEnd: true)
    private var lastPress: ContinuousClock.Instant?
    private var focused: UIElement?
    var requestHasKeyboard: Bool { dock.hasKeyboard }
    var hasDock: Bool { dock.view.visibility == .visible || planDock.view.visibility == .visible }
    private var wrapWidth: Double = 0
    var historySelection: CodexHistorySearchSelection?
    var threadID: String?
    private var news = ConversationNews()
    var speaks = false
    var problem: String?
    private var speech = ConversationSpeech()
    private var dockedPlanTurnID: String?
    var docksPlan = false

    init(answersFromComposer: Bool = false, fadesTop: Bool = false) {
        self.answersFromComposer = answersFromComposer
        selection = ConversationTextSelection(in: stack, scrolledBy: history)
        history.background = ConversationStyle.clear.brush
        history.content = stack
        historyArea = fadesTop ? EdgeFade.area(history, [.top], length: 16) : history
        let transcriptRow = RowDefinition()
        transcriptRow.height = GridLength(value: 1, gridUnitType: .star)
        let dockRow = RowDefinition()
        dockRow.height = GridLength(value: 0, gridUnitType: .auto)
        view.rowDefinitions.append(transcriptRow)
        view.rowDefinitions.append(dockRow)
        view.children.append(historyArea)
        earlierRing.verticalAlignment = .top
        earlierRing.margin = Thickness(left: 0, top: (ConversationStyle.topPadding - earlierRing.height) / 2, right: 0, bottom: 0)
        earlierRing.isHitTestVisible = false
        earlierRing.visibility = .collapsed
        try? AutomationProperties.setName(earlierRing, L10n.string("Loading conversation"))
        view.children.append(earlierRing)
        try? Grid.setRow(dock.view, 1)
        view.children.append(dock.view)
        dock.onLoseKeyboard = { [weak self] in self?.holdKeyboard() }
        planDock.onLoseKeyboard = { [weak self] in self?.holdKeyboard() }
        try? Grid.setRow(planDock.view, 1)
        view.children.append(planDock.view)
        if let marks { view.children.append(marks.view) }
        view.children.append(latest.view)
        latest.onPress = { [weak self] in self?.showLatest() }
        marks?.onMore = { [weak self] in self?.showMore() }
        marks?.onChoose = { [weak self] in self?.show(turn: $0) }
        placeFinding()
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
        history.sizeChanged.addHandler { [weak self] _, _ in self?.viewResized() }
        history.lostFocus.addHandler { [weak self] _, _ in
            if let self, self.history.isTabStop, self.history.focusState == .unfocused { self.history.isTabStop = false }
        }
        history.horizontalScrollBarVisibility = .disabled
        stack.children.append(turnsPanel)
        history.viewChanged.addHandler { [weak self] _, args in self?.scrolled(isMoving: args?.isIntermediate == true) }
        stack.pointerWheelChanged.addHandler { [weak self] _, _ in
            self?.topLoading.readerBeganScrolling()
            self?.hold.readerActs()
            self?.joinOlder()
        }
        view.previewKeyDown.addHandler { [weak self] _, args in
            if let key = args?.key, [.home, .pageUp, .up].contains(key) { self?.finishOpening() }
        }
        history.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .end, self.opening.isCut, !(args.originalSource is TextBox),
                  !ComposerKeys.isShiftDown, !ComposerKeys.isAltDown else { return }
            args.handled = true
            self.showLatest()
        }
        stack.tapped.addHandler { [weak self] _, _ in
            self?.lastPress = .now
            self?.finding?.rail.readerTapped()
        }
        stack.previewKeyDown.addHandler { [weak self] _, args in self?.pressed(args?.key) }
        stack.previewKeyUp.addHandler { [weak self] _, args in self?.pressed(args?.key) }
        stack.gotFocus.addHandler { [weak self] _, args in
            self?.focused = args?.originalSource as? UIElement
            self?.followKeyboard()
            if self?.opening.isUnderway == true, !ConversationTextSelection.isPressed {
                Task { @MainActor in self?.finishOpening() }
            }
        }
        stack.lostFocus.addHandler { [weak self] _, _ in
            self?.focused = nil
            self?.followKeyboard()
        }
        selection.texts = { [weak self] in
            guard let self else { return [] }
            return self.order.flatMap { self.drawn[$0]?.selectableTexts ?? [] }
        }
        hold.takesHome(in: stack)
        hold.lineInView = { [weak self] in self?.lineInView }
        hold.offset = { [weak self] in self?.offset(of: $0) }
        hold.isDrawn = { [weak self] in self?.isDrawn($0) == true }
        hold.isWaiting = { [weak self] in self?.returnsTo != nil }
        hold.onReader = { [weak self] in
            self?.returnsTo = nil
            self?.chosenTurn = nil
        }
        followFind()
        CodeFont.shared.follow(self) { [weak self] in
            guard let self, let shown = self.shown else { return }
            self.actionsChanged = true
            self.show(shown.presentation, conversationID: self.conversationID, requestNote: shown.requestNote)
        }
    }

    private func placeFinding() {
        guard let finding else { return }
        finding.element = { [weak self] in self?.drawn[$0] }
        finding.onPlaced = { [weak self] in self?.readMarks() }
        finding.onJump = { [weak self] in self?.show(mark: $0) }
        finding.pinned.onLoseKeyboard = { [weak self] in self?.holdKeyboard() }
        finding.rail.onLoseKeyboard = { [weak self] in self?.holdKeyboard() }
        finding.rail.onMore = { [weak self] in self?.showMore() }
        finding.rail.senders = { [weak self] in self?.senders }
        view.children.append(finding.pinned.view)
        view.children.append(finding.rail.view)
    }

    private func followKeyboard() {
        guard finding != nil else { return }
        keyboardPlace = focused.flatMap { element in
            guard element.focusState != .pointer, let part = element as? FrameworkElement,
                  let top = top(of: part) else { return nil }
            return top...(top + part.actualHeight)
        }
        readMarks()
    }

    private func readMarks() {
        guard let finding, shown != nil, history.viewportHeight >= 60, let first = opening.reached ?? order.first else { return }
        let top = history.verticalOffset
        let isOnKeyboard = keyboardPlace.map { $0.lowerBound < top + clearance && $0.upperBound > top } ?? false
        finding.read(.init(first: first, offset: top - ConversationStyle.topPadding, viewport: history.viewportHeight,
                           isAtEnd: !opening.isCut && history.scrollableHeight - top <= 1,
                           pins: pinsMessage && !find.isPresented && !isOnKeyboard))
    }

    private func show(mark: ConversationMark) {
        returnsTo = nil
        hasLeapt = false
        chosenTurn = nil
        guard let element = element(of: mark.rowID) else { return }
        try? view.updateLayout()
        let target = element.block(of: mark.id) ?? element.view
        fill { top(of: target).map { $0 - clearance } }
        try? view.updateLayout()
        guard let top = top(of: target) else { return }
        hold.scroll(to: max(0, top - clearance), animated: !hasLeapt)
        if hasLeapt { try? view.updateLayout() }
    }

    func openFind(returnFocus: (@MainActor () -> Void)? = nil) -> Bool {
        guard conversationID != nil else { return false }
        finishOpening()
        let words = selection.words
        find.open(selection: words.utf16.count <= Self.longestSearch ? words : nil) { [weak self] in
            if let returnFocus { returnFocus() } else { self?.holdKeyboard() }
            return true
        }
        if let presentation = rows?.presentation ?? shown?.presentation {
            find.updateSource(.conversation(presentation))
        }
        return true
    }

    var isSearchable: Bool { conversationID != nil }

    func findNext(backward: Bool) -> Bool {
        guard find.isPresented else { return false }
        if backward { find.previous() } else { find.next() }
        return true
    }

    private func useFind(of conversationID: String?) {
        find.letSourceGo()
        finds = finds.filter { $0.value.isPresented }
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
        readMarks()
        for element in drawn.values { element.mark(query, active: active) }
        guard scroll != scrolledTo else { return }
        scrolledTo = scroll
        if let active { show(active) }
    }

    func show(call callID: String) -> Bool {
        guard let rowID = rows?.presentation.turnID(holding: callID), let element = element(of: rowID) else { return false }
        element.reveal(call: callID)
        try? view.updateLayout()
        guard let top = try? element.view.transformToVisual(stack)?.transformPoint(Point(x: 0, y: 0)).y else { return false }
        hold.scroll(to: max(0, Double(top) - clearance))
        try? view.updateLayout()
        return true
    }

    private func element(of rowID: String) -> ConversationTurnElement? {
        guard shown != nil, let rows else { return nil }
        returnsTo = nil
        if drawn[rowID] == nil {
            let ids = rows.presentation.turns.map(\.id)
            guard let target = ids.firstIndex(of: rowID) else { return nil }
            leap(to: target, of: ids)
        } else if opening.hidden(in: openingRows).contains(rowID) {
            joinOlder()
        }
        fill { top(of: rowID) }
        return drawn[rowID]
    }

    private func leap(to target: Int, of ids: [String]) {
        let began = ContinuousClock.now, row = ids[target]
        let first = order.first.flatMap(ids.firstIndex(of:)), last = order.last.flatMap(ids.firstIndex(of:))
        let leap = ConversationLeap(to: target, of: ids.count, drawn: first.flatMap { first in
            last.flatMap { first <= $0 ? first...$0 : nil }
        })
        if leap.isNear {
            window.turnCount = max(window.turnCount, leap.turnCount)
            opening.raise(to: row, in: ids)
            if let last, target > last { opening.cut(after: row, in: ids) }
        } else {
            leaveRows()
            window = ConversationTurnWindow(turnCount: leap.turnCount)
            releasesRows = true
            opening.begin(at: row, in: ids)
            openingRows = ids
            hasLeapt = true
        }
        showAgain()
        fill { top(of: row) }
        let passed = began.duration(to: .now).components
        let milliseconds = passed.seconds * 1000 + passed.attoseconds / 1_000_000_000_000_000
        QAEventLog.shared.write("conversation jumped: \(milliseconds) ms with \(order.count) of \(ids.count) rows")
    }

    private func leaveRows() {
        if focused != nil { holdKeyboard() }
        selection.forget()
    }

    private func fill(to line: () -> Double?) {
        var added = 0
        while opening.isCut, added < ConversationOpening.mostAtOnce {
            var count = 1
            try? view.updateLayout()
            if history.viewportHeight < 60 {
                guard added < ConversationOpening.nearby else { return }
            } else {
                guard let line = line(), let last = order.last.flatMap({ drawn[$0]?.view }), let top = top(of: last) else { return }
                let missing = line + history.viewportHeight - top - last.actualHeight
                guard missing > 0 else { return }
                count = ConversationOpening.more(missing: missing, edgeRow: last.actualHeight, added: added)
            }
            guard opening.lower(in: openingRows, by: count) else { return }
            added += count
            showAgain()
        }
    }

    private func fillAbove(_ line: () -> Double?) {
        var added = 0
        while history.viewportHeight >= 60, added < ConversationOpening.mostAtOnce {
            guard let line = line(), let first = order.first.flatMap({ drawn[$0]?.view }) else { return }
            let missing = history.viewportHeight / 2 - line
            guard missing > 0 else { return }
            guard opening.hidden(in: openingRows).isEmpty else {
                joinOlder()
                continue
            }
            let count = ConversationOpening.more(missing: missing, edgeRow: first.actualHeight, added: added)
            if !opening.raise(in: openingRows, by: count) {
                guard hidesRows else { return }
                window.turnCount = max(window.turnCount, openingRows.count) + count
            }
            added += count
            showAgain()
            try? view.updateLayout()
        }
    }

    private func showAgain() {
        guard let shown else { return }
        show(shown.presentation, conversationID: conversationID, requestNote: shown.requestNote)
    }

    private func row(of match: ConversationFindMatch) -> String {
        let turnID = Self.turnID(ofRow: match.scrollID)
        return rows?.presentation.turns.first { row in
            Self.turnID(ofRow: row.id) == turnID
                && [row.prompt, row.work, row.answers].contains { $0.contains { $0.id == match.unitID } }
        }?.id ?? match.scrollID
    }

    private func show(_ match: ConversationFindMatch) {
        hasLeapt = false
        let turnID = Self.turnID(ofRow: match.scrollID)
        guard var element = self.element(of: row(of: match)) ?? self.element(of: turnID) else { return }
        if element.hides(match) {
            memory(of: turnID).showsWork = true
            redraw(element, fills: false)
            guard let whole = self.element(of: row(of: match)) ?? self.element(of: turnID) else { return }
            element = whole
        }
        let place = element.place(of: match)
        try? view.updateLayout()
        let target: FrameworkElement = place?.block ?? element.view
        let inside = target.actualHeight * (place?.fraction ?? 0)
        fillAbove { top(of: target).map { $0 + inside } }
        guard let top = top(of: target).map({ $0 + inside }) else { return }
        hold.scroll(to: max(0, top - history.viewportHeight / 2), animated: !hasLeapt)
        if hasLeapt { try? view.updateLayout() }
    }

    func show(_ presentation: ConversationPresentation?, conversationID: String?, placeholder: String? = nil,
              isLoading: Bool = false, requestNote: String? = nil) {
        if conversationID != self.conversationID {
            rememberPlace()
            clearRows()
            webImages = TranscriptWebImages()
            self.conversationID = conversationID
            EmbeddedPages.shared.parkForgotten()
            news = ConversationNews()
            speech = ConversationSpeech()
            returnsTo = conversationID.flatMap(ConversationPlaces.shared.place)
            startedReading = nil
            memories = [:]
            useFind(of: conversationID)
            if conversationID != nil { times = ConversationOpeningTimes(began: pressed ?? .now) }
        } else if let pressed {
            times = ConversationOpeningTimes(began: pressed, isKept: true)
        }
        pressed = nil
        guard let presentation, !presentation.turns.isEmpty else {
            endOpening()
            shown = nil
            rows = nil
            hidesRows = false
            dock.show(nil, count: 0)
            planDock.show(nil, of: nil)
            marks?.show([], hasMore: false)
            finding?.update(rows: [], hasMore: false)
            latest.isShown = false
            earlierRing.visibility = .collapsed
            if let presentation { say(presentation, request: nil) }
            let placeholder = isLoading ? L10n.string("Loading conversation")
                : placeholder ?? (presentation == nil ? nil : L10n.string("Start a conversation"))
            guard self.placeholder != placeholder || !order.isEmpty else { return }
            turnsPanel.children.clear()
            drawn = [:]
            order = []
            keepQuestionAnswers()
            questionCards = [:]
            writtenCards = [:]
            self.placeholder = placeholder
            if let placeholder {
                let label: FrameworkElement = isLoading ? ConversationStyle.spinner(size: 16)
                    : ConversationStyle.prose(placeholder, size: 13, tone: .secondary)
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
            learnWidth()
        }
        shown = (presentation, requestNote)
        let rows = rowCache.rows(of: presentation)
        self.rows = rows
        startReading(in: rows.presentation)
        if news.arrived(in: presentation, threadID: threadID) {
            opensAtEnd = true
            chosenTurn = nil
            returnsTo = nil
        }
        let startsOver = opening.isCut
            && (opensAtEnd || opening.isLost(in: rows.presentation.turns.map(\.id)))
        if startsOver {
            leaveRows()
            opening.end()
            opensAtEnd = true
            window = ConversationTurnWindow()
        } else if order.isEmpty, let place = returnsTo?.found(in: rows.presentation, threadID: threadID) {
            let ids = rows.presentation.turns.map(\.id)
            if let target = ids.firstIndex(of: place.turnID) {
                opensAtEnd = false
                window = ConversationTurnWindow(turnCount: ConversationLeap(to: target, of: ids.count, drawn: nil).turnCount)
                opening.begin(at: place.turnID, in: ids)
            }
        }
        window.earliestTurnID = opensAtEnd || releasesRows || hold.isResting ? nil : firstDrawn(in: rows.presentation)
        releasesRows = false
        let windowed = window.apply(to: rows.presentation)
        hidesRows = windowed.earlier.isLocal
        let loadsMore = windowed.earlier != .none && (loadEarlier != nil || hidesRows)
        earlierKey = loadsMore ? "\(windowed.earlier)|\(windowed.turns.first?.id ?? "")" : nil
        if loadsAhead, !isLoadingEarlier { topLoading.loadEnded(at: earlierKey) }
        var listed = Set<String>()
        let oldRows = openingRows
        openingRows = windowed.turns.map(\.id).filter { listed.insert($0).inserted }
        finding?.update(rows: windowed.turns, hasMore: loadsMore)
        if startsOver || (order.isEmpty && opensAtEnd) {
            opening.begin(with: openingRows)
            draw(windowed, of: rows, requestNote: requestNote)
            while opening.isUnderway, history.viewportHeight < 60
                    || !ConversationOpening.fills(history.scrollableHeight, of: history.viewportHeight) {
                if history.viewportHeight < 60 { opening.end() } else { _ = opening.widen(in: openingRows, joining: true) }
                draw(windowed, of: rows, requestNote: requestNote)
            }
        } else {
            opening.follow(openingRows, from: oldRows)
            draw(windowed, of: rows, requestNote: requestNote)
        }
        if let marks {
            let recent = rows.recentTurns(with: windowed.turns), last = opening.last.map(rows.turnID(of:))
            let place = last.flatMap { last in recent.firstIndex { $0.id == last } }
            let marked = ConversationOpening.marked(recent.count, last: place)
            marks.show(recent.prefix(marked).map(ConversationTurnMarks.Mark.init), hasMore: loadsMore)
        }
        if find.isPresented { find.updateSource(.conversation(rows.presentation)) }
        let keepsPlace = returnsTo != nil
        returnToPlace(in: rows.presentation, isLoading: isLoading)
        if !showHistoryMatch(in: rows.presentation, keepsPlace: keepsPlace) { followPlace() }
        noteDrawing()
        drawSlices()
        followSenders()
    }

    private func followSenders() {
        guard ConversationStyle.look.isDesign else { return }
        sendersGeneration += 1
        let current = sendersGeneration
        guard !isPaused else { return }
        let told = order.compactMap { drawn[$0] }.filter(\.hasSenders)
        guard !told.isEmpty else { return }
        let changed = withObservationTracking { told.filter(\.hasOtherSenders) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.sendersGeneration == current else { return }
                self.followSenders()
            }
        }
        for element in changed { element.draw() }
    }

    private func clearRows() {
        finding?.rail.close()
        leaveOpening()
        keepAnswers()
        keepQuestionAnswers()
        shown = nil
        rows = nil
        opensAtEnd = true
        chosenTurn = nil
        planDock.show(nil, of: nil)
        window = ConversationTurnWindow()
        selection.forget()
        dock.show(nil, count: 0)
        placeholder = nil
        turnsPanel.children.clear()
        drawn = [:]
        order = []
        cards = [:]
        questionCards = [:]
        writtenCards = [:]
        rowCache = ConversationTurnRowCache()
        rowCache.splitsFolded = { [weak self] in self?.memories[$0.id]?.showsWork != true }
        rowCache.splitsOpened = { [weak self] in self?.memories[$0.id]?.showsWork == true }
        topLoading = TranscriptTopLoading()
        hold.begin()
    }

    func letRowsGo() -> Bool {
        guard isPaused, shown != nil, !order.isEmpty, KeptKeyboard(in: view) == nil else { return false }
        if returnsTo == nil { returnsTo = leftAt }
        clearRows()
        find.letSourceGo()
        return true
    }

    private func drawSlices() {
        guard slices == nil, opening.isUnderway || needsMoreBelow, !isPaused else { return }
        slices = Task { @MainActor [weak self] in
            var pause = Swift.Duration.milliseconds(8)
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self else { return }
                guard let next = self.drawSlice() else { return self.slices = nil }
                pause = next
            }
        }
    }

    private var needsMoreBelow: Bool {
        opening.isCut && ConversationOpening.needsMoreBelow(history.verticalOffset, of: history.scrollableHeight,
                                                           viewport: history.viewportHeight)
    }

    private func drawSlice() -> Swift.Duration? {
        let page = ConversationOpening.Page(isSeen: !isPaused, isStill: hold.isStill,
                                            isPressed: ConversationTextSelection.isPressed, needsMoreBelow: needsMoreBelow)
        switch opening.next(in: openingRows, on: page) {
        case .stop:
            noteDrawing()
            return nil
        case .wait: return .milliseconds(50)
        case .join: joinOlder()
        case .lower:
            _ = opening.lower(in: openingRows)
            bringOlder()
        case .draw:
            _ = opening.widen(in: openingRows)
            bringOlder()
        }
        return opening.isUnderway || needsMoreBelow ? .milliseconds(8) : nil
    }

    private func bringOlder() {
        try? view.updateLayout()
        bringsOlder = true
        showAgain()
        bringsOlder = false
    }

    private func joinOlder() {
        guard !opening.hidden(in: openingRows).isEmpty else { return }
        try? view.updateLayout()
        opening.join(in: openingRows)
        bringOlder()
        try? view.updateLayout()
    }

    private func finishOpening() {
        guard opening.isUnderway else { return }
        try? view.updateLayout()
        opening.finish()
        bringOlder()
        try? view.updateLayout()
    }

    private func stopSlices() {
        slices?.cancel()
        slices = nil
        leaveTimes()
    }

    private func leaveOpening() {
        stopSlices()
        endOpening()
    }

    private func endOpening() {
        opening.end()
        openingRows = []
        placeOlder()
    }

    private func noteDrawing() {
        guard var times, !order.isEmpty else { return }
        if times.first == nil {
            try? view.updateLayout()
            times.first = times.mark(turns: drawnTurns)
        }
        self.times = times
        guard !opening.isUnderway else { return }
        QAEventLog.shared.write(times.line(last: times.mark(turns: drawnTurns)))
        self.times = nil
    }

    private func leaveTimes() {
        if let times, times.first != nil {
            QAEventLog.shared.write(times.line(last: times.mark(turns: drawnTurns), isLeft: true))
        }
        times = nil
    }

    private var drawnTurns: Int { Set(order.map(Self.turnID(ofRow:))).count }

    @discardableResult
    private func placeOlder() -> Bool {
        let above = opening.hidden(in: openingRows).reduce(0.0) { height, id in
            height + (drawn[id].map { Double($0.view.desiredSize.height) + ConversationStyle.turnSpacing } ?? 0)
        }
        guard abs(turnsPanel.margin.top + above) > 0.01 else { return false }
        turnsPanel.margin = Thickness(left: 0, top: -above, right: 0, bottom: 0)
        return true
    }

    private func showHistoryMatch(in presentation: ConversationPresentation, keepsPlace: Bool) -> Bool {
        guard let historySelection, let conversationID else { return false }
        let isSought = ConversationPlaces.shared.takesSoughtMatch(of: conversationID)
        let isNew = ConversationPlaces.shared.takesNewMatch(historySelection, of: conversationID)
        guard isSought || isNew else { return false }
        let keepsPlace = keepsPlace && !isSought
        guard !keepsPlace, let rowID = presentation.firstHistoryMatch else { return false }
        show(turn: rowID, animated: false)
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
        row(above: history.verticalOffset + ConversationStyle.topPadding + 8) ?? order.first
    }

    private func placedTop(of element: FrameworkElement) -> Double? {
        element.actualHeight > 0 ? top(of: element) : nil
    }

    private func row(above line: Double) -> String? {
        PlacedRows.last(of: order.count, above: line) { drawn[order[$0]].flatMap { placedTop(of: $0.view) } }.map { order[$0] }
    }

    private struct HeldLine {
        let row: String
        let block: FrameworkElement
        let top: Double
        let height: Double
        let into: Double
        var belowRow = 0.0

        func place(in now: Double) -> Double { into < height ? into * now / height : now + into - height }
    }

    private var lineInView: HeldLine? {
        let line = history.verticalOffset + ConversationStyle.topPadding + 0.5
        guard let row = row(above: line), let element = drawn[row], let rowTop = top(of: row) else { return nil }
        func held(_ blocks: [FrameworkElement]) -> HeldLine? {
            last(of: blocks, above: line).map {
                HeldLine(row: row, block: $0.block, top: $0.top, height: $0.block.actualHeight, into: line - $0.top,
                         belowRow: line - rowTop)
            }
        }
        let block = held(element.blocks)
        if let words = held(element.textBlocks), words.top >= (block?.top ?? 0) - 0.5 { return words }
        return block
    }

    private func last(of blocks: [FrameworkElement], above line: Double) -> (block: FrameworkElement, top: Double)? {
        guard let block = PlacedRows.last(of: blocks.count, above: line, top: { placedTop(of: blocks[$0]) }).map({ blocks[$0] }),
              let top = top(of: block) else { return nil }
        return (block, top)
    }

    private func isDrawn(_ line: HeldLine) -> Bool {
        drawn[line.row]?.holds(line.block) == true || order.contains { drawn[$0]?.holds(line.block) == true }
    }

    private func offset(of line: HeldLine) -> Double? {
        let above = ConversationStyle.topPadding + 0.5
        if isDrawn(line), let top = top(of: line.block) { return top + line.place(in: line.block.actualHeight) - above }
        if let top = top(of: line.row) { return top + line.belowRow - above }
        return top(of: Self.turnID(ofRow: line.row)).map { $0 - ConversationStyle.topPadding }
    }

    private func pressed(_ key: VirtualKey?) {
        if key == .enter || key == .space { lastPress = .now }
    }

    private var wasJustPressed: Bool { lastPress.map { $0.duration(to: .now) < .milliseconds(300) } ?? false }

    private func contentResized() {
        guard !isPlacing else { return }
        let width = turnsPanel.actualWidth, isWrappedAnew = width != wrapWidth
        wrapWidth = width
        hold.notice()
        let isPlacedAnew = placeOlder()
        if keyboardPlace != nil { followKeyboard() }
        if !isWrappedAnew, wasJustPressed { hold.readerStands() } else if !isPlacedAnew { hold.keep() }
        keepEnd()
        hold.lookSoon()
        drawSlices()
    }

    private func viewResized() {
        finding?.rail.fit(width: view.actualWidth, height: history.actualHeight)
        hold.notice()
        hold.keep()
        keepEnd()
        hold.lookSoon()
        drawSlices()
        if returnsTo != nil, history.viewportHeight >= 60 {
            Task { @MainActor [weak self] in
                if let self, let rows = self.rows { self.returnToPlace(in: rows.presentation, isLoading: true) }
            }
        }
    }

    private func keepEnd() {
        if hold.isResting, returnsTo == nil { hold.scrollToEnd() }
        followPlace()
        if hidesRows, leavesRoom { Task { @MainActor [weak self] in self?.fillRoom() } }
    }

    private var leavesRoom: Bool { !opening.isCut && history.viewportHeight >= 60 && history.scrollableHeight < 1 }

    private func fillRoom() {
        if hidesRows, leavesRoom { finishOpening() }
        if hidesRows, leavesRoom { showMore() }
    }

    private func followPlace() {
        hold.standStill()
        let isAtEnd = isAtEnd || (hold.isResting && returnsTo == nil)
        latest.isShown = shown != nil && !isAtEnd && history.viewportHeight >= 60
        let isRingShown = shown != nil && isLoadingEarlier && history.verticalOffset < 4
        if isRingShown != (earlierRing.visibility == .visible) { earlierRing.visibility = isRingShown ? .visible : .collapsed }
        if let marks {
            let row = chosenTurn ?? (isAtEnd ? order.last : turnInView)
            marks.focus(on: row.flatMap { rows?.turnID(of: $0) })
        }
        readMarks()
    }

    func rememberPlace() {
        guard let conversationID, shown != nil, !order.isEmpty, returnsTo == nil else { return }
        saveReading()
        leftAt = hold.isResting ? nil : placeInView
        guard !hold.isResting else { return ConversationPlaces.shared.forget(conversationID) }
        guard let place = leftAt else { return }
        ConversationPlaces.shared.keep(place, of: conversationID)
    }

    private var placeInView: ConversationPlaces.Place? {
        guard let turn = turnInView, let top = top(of: turn) else { return nil }
        return ConversationPlaces.Place(turnID: turn, offset: history.verticalOffset - top)
    }

    private func startReading(in presentation: ConversationPresentation) {
        guard let reading else { return }
        if let startedReading, reading.position !== startedReading {
            saveReading()
            reading.position.goOn(from: startedReading)
            self.startedReading = reading.position
        }
        guard reading.position !== startedReading else {
            if order.isEmpty, let place = returnsTo {
                let isRenamed = place.found(in: presentation, threadID: threadID) == nil
                if isRenamed { returnsTo = ConversationPlaces.Place(reading.position.bookmark) ?? place }
                return
            }
            guard !order.isEmpty, !hold.isResting, returnsTo == nil else { return }
            let isRenamed = presentation.turns.last { drawn[$0.id] != nil } == nil || losesPlace(in: presentation)
            if isRenamed { returnsTo = ConversationPlaces.Place(reading.position.bookmark) }
            return
        }
        startedReading = reading.position
        let earlier = reading.earlier?.bookmark
        if let earlier, earlier != TranscriptReadingBookmark() { reading.earlier?.bookmark = TranscriptReadingBookmark() }
        guard returnsTo == nil else { return }
        returnsTo = ConversationPlaces.Place(ConversationAnchorResolver(presentation: presentation, threadID: threadID)
            .startingBookmark(saved: reading.position.bookmark, earlier: earlier))
    }

    private func losesPlace(in presentation: ConversationPresentation) -> Bool {
        guard !switches.isEmpty, let turn = turnInView.map(Self.turnID(ofRow:)) else { return false }
        return !presentation.turns.contains { $0.id == turn }
    }

    private func saveReading() {
        guard let startedReading, shown != nil, !order.isEmpty, returnsTo == nil, history.viewportHeight >= 60 else { return }
        if hold.isResting {
            startedReading.bookmark = TranscriptReadingBookmark()
        } else if let place = placeInView, let height = drawn[place.turnID]?.view.actualHeight,
                  let bookmark = place.bookmark(rowHeight: height) {
            startedReading.bookmark = bookmark
        }
    }

    private func returnToPlace(in presentation: ConversationPresentation, isLoading: Bool) {
        guard let returnsTo else { return }
        guard let place = returnsTo.found(in: presentation, threadID: threadID) else {
            if returnsTo.share != nil, !isLoading { self.returnsTo = nil }
            return
        }
        try? view.updateLayout()
        guard history.viewportHeight >= 60 else { return }
        self.returnsTo = nil
        guard let element = element(of: place.turnID) else { return }
        fill { top(of: place.turnID).map { $0 + place.distance(rowHeight: element.view.actualHeight) } }
        try? view.updateLayout()
        guard let top = top(of: place.turnID) else { return }
        hold.scroll(to: max(0, top + place.distance(rowHeight: element.view.actualHeight)))
        try? view.updateLayout()
    }

    private func show(turn turnID: String, animated: Bool = true) {
        returnsTo = nil
        hasLeapt = false
        chosenTurn = turnID
        guard element(of: turnID) != nil else { return }
        try? view.updateLayout()
        guard let top = top(of: turnID) else { return }
        hold.scroll(to: max(0, top - clearance), animated: animated && !hasLeapt)
        if hasLeapt { try? view.updateLayout() }
    }

    private func showLatest() {
        returnsTo = nil
        chosenTurn = nil
        if shown != nil, opening.isCut {
            opensAtEnd = true
            showAgain()
        } else if shown != nil, !find.isPresented, window != ConversationTurnWindow() {
            window = ConversationTurnWindow()
            releasesRows = true
            showAgain()
        }
        try? view.updateLayout()
        hold.scrollToEnd(animated: true)
    }

    private func learnWidth() {
        try? view.updateLayout()
        fitColumn()
    }

    private func fitColumn() {
        let width = min(WindowsTheme.contentWidth, max(0, view.actualWidth))
        guard width > 0, width != stack.width else { return }
        hold.columnChanges()
        opening.join(in: openingRows)
        placeOlder()
        stack.width = width
    }

    private func showMore() {
        finishOpening()
        guard let shown, let rows else { return }
        if window.apply(to: rows.presentation).earlier.isLocal {
            window = window.widened(in: rows.presentation)
            show(shown.presentation, conversationID: conversationID, requestNote: shown.requestNote)
        } else {
            window = ConversationTurnWindow(turnCount: max(window.turnCount, rows.presentation.turns.count)
                                                + ConversationTurnWindow.step)
            loadEarlier?()
        }
    }

    private func scrolled(isMoving: Bool) {
        let byReader = hold.scrolled(isMoving: isMoving)
        topLoading.scrolled(byReader: byReader, goesOn: isMoving)
        followPlace()
        if !isMoving { saveReading() }
        drawSlices()
        if opening.isUnderway {
            if byReader, ConversationOpening.nearsTop(history.verticalOffset, of: history.viewportHeight) {
                Task { @MainActor [weak self] in self?.finishOpening() }
            }
            return
        }
        let reach = loadsAhead ? TranscriptTopLoading.reach(ahead: history.viewportHeight) : TranscriptTopLoading.reach
        guard history.viewportHeight >= 60,
              topLoading.shouldLoad(offset: history.verticalOffset, reach: reach, userDriven: byReader, key: earlierKey) else { return }
        Task { @MainActor [weak self] in self?.showMore() }
    }

    private func draw(_ presentation: ConversationPresentation, of rows: ConversationTurnRows, requestNote: String?) {
        let followsEnd = opensAtEnd || hold.isResting
        opensAtEnd = false
        let belowTop = history.scrollableHeight - history.verticalOffset
        let ids = Array(opening.drawn(of: openingRows)), listed = Set(ids)
        let earlierArrived = ids.first != order.first
            && order.contains { listed.contains($0) || listed.contains(Self.turnID(ofRow: $0)) }
        let redrawsAll = requestNote != self.requestNote || actionsChanged
        self.requestNote = requestNote
        actionsChanged = false
        var context = turnContext(harness: presentation.harness)
        context.notices = notices
        context.limitCardEntryID = presentation.limitCardEntryID
        context.chooseLimitAccount = chooseLimitAccount
        context.chooseOtherHarness = chooseOtherHarness
        context.suggestions = suggestions
        context.senders = senders
        context.agents = agents
        context.shellRun = shellRun
        context.keepEnd = { [weak self] change in
            let followsEnd = self?.isAtEnd == true
            change()
            if followsEnd { self?.scrollToEnd() }
        }
        context.wholeTurn = { [weak self] row in
            let turnID = Self.turnID(ofRow: row.id)
            return self?.shown?.presentation.turns.last { $0.id == turnID } ?? row
        }
        context.redraw = { [weak self] element in self?.redraw(element) ?? element }
        context.holdKeyboard = { [weak self] in self?.holdKeyboard() }
        context.loadMoreItems = loadMoreItems
        context.loadLineDetail = loadLineDetail
        context.links = placedLinks
        context.answers = ConversationPlaces.shared.answers(of: conversationID)
        context.selection = selection
        context.connectorViews = connectorViews
        context.surface = surface
        if !switches.isEmpty || !placedSwitches.isEmpty {
            context.switchMarks = switches.isEmpty ? placedSwitches
                : HarnessSwitchMark.placements(switches, in: rows.turns.turns, codexTurnIDs: codexTurnIDs)
            context.openHandoff = openHandoff
        }
        let asking = rows.recentTurns(with: presentation.turns).filter { !$0.requests.isEmpty }
        let plan = docksPlan ? rows.turns.composerPlan(hasWaitingRequest: !asking.isEmpty) : nil
        let planTurnID = plan == nil ? nil : rows.turns.turns.last?.id
        let undocked = planTurnID == dockedPlanTurnID ? [] : [planTurnID, dockedPlanTurnID].compactMap(\.self)
        dockedPlanTurnID = planTurnID
        context.dockedPlanTurnID = planTurnID
        context.latestEndedTurnID = presentation.turns.last.flatMap { $0.status.isTerminal ? Self.turnID(ofRow: $0.id) : nil }
        if let turnID = context.latestEndedTurnID { keepWrittenAnswers(of: turnID) }
        planDock.show(plan, of: planTurnID)
        let limit = LimitState(context.notices, card: presentation.limitCardEntryID, refusal: paymentRefusal)
        let limitChanged = limit != limitState
        limitState = limit
        let offers = [startsTurns, offersRetry, isStartingTurn, nextStepsWait != nil]
        let latestChanged = limitChanged || offers != drawnOffers
        drawnOffers = offers
        for card in questionCards.values { card.reopen(for: CodexUnsentReplies.shared.replies) }
        let skips = CodexQuestionSkips.shared.itemIDs, skipped = skips == drawnSkips ? [] : skips.subtracting(drawnSkips)
        drawnSkips = skips
        if !followsEnd { hold.take() }
        let line = hold.line
        let focus = ids == order ? nil : MovedFocus(focused)
        let placed = order.compactMap { drawn[$0]?.view }
        let (ends, moved) = letRowsChange(to: presentation.turns.filter { listed.contains($0.id) }, of: rows)
        for end in ends { drawn[end.id]?.update(end, part: Self.part(of: end.id, in: rows), context: context) }
        var next: [String: ConversationTurnElement] = [:]
        var activeQuestionKeys = Set<String>()
        for turn in presentation.turns {
            if let answered = turn.actions.answeredQuestions {
                activeQuestionKeys.insert(Self.questionCardKey(for: turn, questions: answered.questions, isAnswered: true))
            }
            let waiting = CodexQuestionSkips.shared.unskipped(turn.actions.questionsToAnswer)
            if !waiting.isEmpty && (!turn.status.isTerminal || turn.actions.answeredQuestions == nil) {
                activeQuestionKeys.insert(Self.questionCardKey(for: turn, questions: waiting, isAnswered: false))
            }
            guard listed.contains(turn.id) else { continue }
            let part = Self.part(of: turn.id, in: rows)
            if let element = drawn[turn.id] {
                let latestRedraws = latestChanged && turn.id == presentation.turns.last?.id
                let isSame = turn.isUnchanged(from: element.turn) || turn == element.turn
                let losesQuestion = !skipped.isEmpty && turn.actions.questionsToAnswer.contains { skipped.contains($0.itemID) }
                let turnsQuestions = element.answersWrittenQuestions != element.isLatestEnded(in: context)
                if redrawsAll || latestRedraws || losesQuestion || turnsQuestions || undocked.contains(turn.id)
                    || element.part != part || !isSame || element.switchMark != element.switchMark(in: context) {
                    element.update(turn, part: part, context: context)
                }
                next[turn.id] = element
            } else {
                let element = ConversationTurnElement(turn: turn, part: part, memory: memory(of: rows.turnID(of: turn.id)),
                                                      context: context)
                element.isPaused = isPaused
                finding?.follow(element)
                if let query = find.result?.query { element.mark(query, active: find.activeMatch) }
                next[turn.id] = element
            }
        }
        questionCards = questionCards.filter { activeQuestionKeys.contains($0.key) }
        if let conversationID {
            OpenAnswers.shared.retain(of: Self.questionPlace(conversationID)) { activeQuestionKeys.contains($0) }
        }
        let front = asking.first.flatMap { turn in
            turn.requests.first.map {
                card(for: $0, in: turn, composerKeys: answersFromComposer ? ComposerSendKeys.shared.choice.keys : nil)
            }
        }
        if !cards.isEmpty {
            let asked = Set((presentation.turns + asking).flatMap { turn in
                turn.allRequests.map { Self.cardKey(for: $0, in: turn) }
            })
            cards = cards.filter { asked.contains($0.key) }
        }
        if let conversationID, OpenAnswers.shared.holds(conversationID) {
            let pending = Set((presentation.turns + asking).flatMap { turn in
                turn.allRequests.filter { $0.state == .pending }.map { Self.cardKey(for: $0, in: turn) }
            })
            OpenAnswers.shared.retain(of: conversationID) { pending.contains($0) }
        }
        if ends.isEmpty, ids.starts(with: order) {
            for id in ids.dropFirst(order.count) {
                if let element = next[id] { turnsPanel.children.append(element.view) }
            }
        } else {
            turnsPanel.keepChildren(ids.compactMap { next[$0]?.view }, shown: placed)
        }
        drawn = next
        order = ids
        for end in ends { memory(of: rows.turnID(of: end.id)).moving = nil }
        selection.contentChanged()
        dock.show(front, count: asking.reduce(0) { $0 + $1.requests.count })
        say(presentation, request: front?.request)
        let hidesOlder = !opening.hidden(in: ids).isEmpty
        if hidesOlder {
            isPlacing = true
            try? view.updateLayout()
            isPlacing = false
        }
        let joins = placeOlder() && !hidesOlder
        if !ends.isEmpty, let focus {
            try? view.updateLayout()
            focus.restore()
        }
        if let moved, history.focusState != .unfocused {
            try? view.updateLayout()
            let parts = ids.filter { Self.turnID(ofRow: $0) == moved.turnID }.compactMap { next[$0] }
            _ = parts.contains { $0.take(moved.keyboard) } || parts.contains { $0.takeAtHeader(moved.keyboard) }
        }
        guard !followsEnd else {
            return bringsOlder && belowTop > 1 ? stand(belowTop, moves: !hidesOlder && (joins || earlierArrived)) : scrollToEnd()
        }
        guard !ends.isEmpty || earlierArrived || joins || hidesOlder else { return }
        try? view.updateLayout()
        if !hold.keep(line), earlierArrived || joins {
            hold.scroll(to: max(0, history.scrollableHeight - belowTop))
        }
    }

    private func stand(_ belowTop: Double, moves: Bool) {
        try? view.updateLayout()
        guard moves else { return }
        hold.scroll(to: max(0, history.scrollableHeight - belowTop))
        try? view.updateLayout()
        hold.readerStands()
    }

    private func say(_ presentation: ConversationPresentation, request: ConversationRequest?) {
        guard speaks else { return }
        let words = speech.words(for: .init(presentation, request: request, notice: problem))
        guard !words.isEmpty, ScreenReader.isInFront(history) else { return }
        ScreenReader.say(words.joined(separator: "\n"), from: history, about: .conversation)
        QAEventLog.shared.write("told the screen reader: \(words.count) in the conversation")
    }

    private func firstDrawn(in presentation: ConversationPresentation) -> String? {
        guard let first = order.first else { return nil }
        return presentation.turns.contains { $0.id == first } ? first : Self.turnID(ofRow: first)
    }

    private static func part(of rowID: String, in rows: ConversationTurnRows) -> ConversationTurnElement.Part {
        .init(kind: rows.part(of: rowID), folded: rows.foldedPart(of: rowID))
    }

    @discardableResult
    private func redraw(_ element: ConversationTurnElement, fills: Bool = true) -> ConversationTurnElement {
        let turnID = Self.turnID(ofRow: element.turn.id)
        rowCache.forget(turnID)
        guard let shown, let row = drawn[element.turn.id], case let next = rowCache.rows(of: shown.presentation),
              Self.part(of: row.turn.id, in: next) != row.part
                || next.presentation.turns.first(where: { $0.id == row.turn.id }) != row.turn else {
            element.draw()
            return element
        }
        hold.leaveEnd()
        let ids = next.presentation.turns.map(\.id)
        if memory(of: turnID).showsWork, next.part(of: turnID) != .whole {
            opening.cut(after: turnID, in: ids)
            openingRows = ids
            hasLeapt = true
        }
        if opening.isCut { turnsPanel.minHeight = turnsPanel.actualHeight }
        showAgain()
        let offset = history.verticalOffset
        if fills { fill { offset } }
        turnsPanel.minHeight = 0
        return drawn[turnID] ?? element
    }

    func holdKeyboard() {
        guard !WindowKeyboard.waits(for: history, { [weak self] in self?.holdKeyboard() }) else { return }
        history.isTabStop = true
        _ = try? history.focus(.programmatic)
    }

    private typealias MovedKeyboard = (turnID: String, keyboard: ConversationTurnElement.WorkKeyboard)

    private func letRowsChange(to next: [ConversationTurn], of rows: ConversationTurnRows) -> ([ConversationTurn], MovedKeyboard?) {
        let listed = Set(next.map(\.id)), gone = order.filter { !listed.contains($0) }
        let came = listed.filter { drawn[$0] == nil }
        guard !order.isEmpty, !gone.isEmpty || !came.isEmpty else { return ([], nil) }
        let before = Dictionary(order.map { (Self.turnID(ofRow: $0), $0) }) { _, last in last }
        let after = Dictionary(next.map { (rows.turnID(of: $0.id), $0) }) { _, last in last }
        var ends: [ConversationTurn] = [], moved: MovedKeyboard?
        for turnID in Set((gone + came).map(Self.turnID(ofRow:))) {
            guard let old = before[turnID], let end = after[turnID] else { continue }
            if old != end.id, listed.contains(old), let part = drawn[old]?.part, part == Self.part(of: old, in: rows) { continue }
            memory(of: turnID).moving = .init()
            let element = drawn.removeValue(forKey: old)
            let left = gone.filter { Self.turnID(ofRow: $0) == turnID }.compactMap { drawn.removeValue(forKey: $0) }
                + [drawn[end.id]].compactMap(\.self)
            if let keyboard = left.lazy.compactMap(\.workKeyboard).first {
                moved = (turnID, keyboard)
                holdKeyboard()
            }
            for part in left { part.leaveRow() }
            drawn[end.id] = element
            ends.append(end)
        }
        return (ends, moved)
    }

    private func memory(of turnID: String) -> ConversationTurnMemory {
        let memory = memories[turnID] ?? ConversationTurnMemory()
        memories[turnID] = memory
        return memory
    }

    private func keepPlace(_ change: @MainActor () -> Void) {
        hold.notice()
        let followsEnd = hold.isResting && returnsTo == nil
        if !followsEnd { hold.take() }
        change()
        if followsEnd {
            scrollToEnd()
        } else {
            try? view.updateLayout()
        }
        try? view.updateLayout()
    }

    private func scrollToEnd() {
        try? view.updateLayout()
        hold.scrollToEnd()
    }

    private var isAtEnd: Bool {
        !opening.isCut && ConversationEndRest.isAtEnd(history.verticalOffset, of: history.scrollableHeight)
    }

    private static func turnID(ofRow id: String) -> String { ConversationTurnRows.turnID(ofPart: id) ?? id }

    private func turnContext(harness: HarnessKind) -> ConversationTurnContext {
        ConversationTurnContext(
            harness: harness, workspaceURL: workspaceURL,
            card: { [weak self] request, turn in
                self?.card(for: request, in: turn) ?? RequestCard(request: request, respond: nil, note: nil)
            },
            questionCard: { [weak self] turn, questions, answers, onAnswer in
                self?.questionCard(for: turn, questions: questions, answers: answers, onAnswer: onAnswer)
                    ?? CodexQuestionCard(questions: .asked(questions), answers: answers, onAnswer: onAnswer,
                                         look: RequestLook.current)
            },
            retry: offersRetry ? retry : nil, signIn: signIn, restoreRequest: restoreRequest,
            editMessage: editMessage, fork: fork, restoreFiles: restoreFiles,
            answerQuestion: startsTurns ? answerQuestion : nil, answerQuestionWhileWorking: answerQuestionWhileWorking,
            answerWrittenQuestion: answerWrittenQuestion,
            writtenCard: { [weak self] place, questions in
                self?.writtenCard(for: questions, at: place)
                    ?? CodexQuestionCard(questions: .written(questions), look: RequestLook.current)
            },
            implementPlan: startsTurns ? implementPlan : nil,
            isStartingTurn: isStartingTurn, nextStepsWait: nextStepsWait, showHarnessSettings: showHarnessSettings
        )
    }

    private func questionCard(for turn: ConversationTurn, questions: [CodexAsyncQuestion],
                              answers: [String: ConversationQuestionAnswer]?,
                              onAnswer: (@MainActor (String) -> Void)?) -> CodexQuestionCard {
        let key = Self.questionCardKey(for: turn, questions: questions, isAnswered: answers != nil)
        if let card = questionCards[key] {
            card.update(questions: .asked(questions), answers: answers, onAnswer: onAnswer)
            return card
        }
        let ids = questions.map(\.itemID), start = Self.questionCardStart(for: turn, isAnswered: false)
        func asksAlike(_ key: String, _ asked: [String]) -> Bool { key.hasPrefix(start) && !Set(asked).isDisjoint(with: ids) }
        if answers == nil, let (earlier, card) = questionCards.first(where: { asksAlike($0.key, $0.value.asked) }) {
            questionCards[earlier] = nil
            questionCards[key] = card
            card.update(questions: .asked(questions), answers: nil, onAnswer: onAnswer)
            return card
        }
        let card = CodexQuestionCard(questions: .asked(questions), answers: answers, onAnswer: onAnswer, look: requestLook)
        if answers == nil, let conversationID {
            let place = Self.questionPlace(conversationID)
            if let draft = OpenAnswers.shared.take(key, of: place)
                ?? OpenAnswers.shared.take(of: place, where: { asksAlike($0, $1.asked) }) { card.takeBack(draft) }
        }
        card.wait = nextStepsWait
        questionCards[key] = card
        return card
    }

    private static func questionCardKey(for turn: ConversationTurn, questions: [CodexAsyncQuestion],
                                        isAnswered: Bool) -> String {
        questionCardStart(for: turn, isAnswered: isAnswered) + questions.map(\.itemID).joined(separator: ",")
    }

    private static func questionCardStart(for turn: ConversationTurn, isAnswered: Bool) -> String {
        "\(turnID(ofRow: turn.id))\n\(isAnswered ? "answered" : "pending")\n"
    }

    private func writtenCard(for questions: [CodexUserQuestion], at place: String) -> CodexQuestionCard {
        let key = place + "\n" + questions.map(\.copyText).joined(separator: "\n")
        if let card = writtenCards[key] { return card }
        let card = CodexQuestionCard(questions: .written(questions), look: requestLook)
        if let conversationID, let draft = OpenAnswers.shared.take(key, of: Self.writtenPlace(conversationID)) {
            card.takeBack(draft)
        }
        writtenCards[key] = card
        return card
    }

    private func keepWrittenAnswers(of turnID: String) {
        writtenCards = writtenCards.filter { $0.key.hasPrefix(turnID + "\n") }
        guard let conversationID else { return }
        OpenAnswers.shared.retain(of: Self.writtenPlace(conversationID)) { $0.hasPrefix(turnID + "\n") }
    }

    private func card(for request: ConversationRequest, in turn: ConversationTurn,
                      composerKeys: SendShortcut? = nil) -> RequestCard {
        let key = Self.cardKey(for: request, in: turn)
        if let card = cards[key] {
            card.update(request, respond: respond, note: requestNote, composerKeys: composerKeys)
            card.confirm = confirmAnswer
            card.isTaken = answerIsTaken
            return card
        }
        let card = RequestCard(request: request, respond: respond, note: requestNote, workspaceURL: workspaceURL, links: placedLinks,
                               composerKeys: composerKeys, doors: requestDoors)
        card.confirm = confirmAnswer
        card.isTaken = answerIsTaken
        if request.state == .pending, let conversationID, let draft = OpenAnswers.shared.take(key, of: conversationID) {
            card.takeBack(draft)
        }
        cards[key] = card
        return card
    }

    private var requestDoors: RequestCardDoors {
        let harness = shown?.presentation.harness
        let takesReason = harness.map { ConversationRequestControls.takesDenialReasons($0) } ?? false
        return RequestCardDoors(
            look: requestLook, planLook: planLook, takesReason: takesDenialReasons && takesReason,
            modes: proceedWithPlan == nil ? nil : harness.flatMap { ConversationPlanProceed.offered(by: $0) },
            proceed: { [weak self] request, mode in self?.proceedWithPlan?(request, mode) })
    }

    private func keepAnswers() {
        guard let conversationID, let stillAsks else { return }
        OpenAnswers.shared.keep(cards.compactMapValues(\.openAnswer), of: conversationID) { stillAsks(conversationID, true) }
    }

    private func keepQuestionAnswers() {
        guard let conversationID, let stillAsks else { return }
        for (cards, place) in [(questionCards, Self.questionPlace(conversationID)), (writtenCards, Self.writtenPlace(conversationID))] {
            OpenAnswers.shared.keep(cards.compactMapValues(\.openAnswer), of: place) { stillAsks(conversationID, false) }
        }
    }

    private static func questionPlace(_ conversationID: String) -> String { conversationID + "\nquestions" }

    private static func writtenPlace(_ conversationID: String) -> String { conversationID + "\nwritten" }

    private static func cardKey(for request: ConversationRequest, in turn: ConversationTurn) -> String {
        turnID(ofRow: turn.id) + "\n" + request.id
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
    let canAutoContinue: Bool
    let autoContinueRefusals: Int
    let switchError: String?
    let movingAccount: String?
    let isArchived: Bool
    let hostOffers: [Bool]
    let account: AccountChoice.ID?
    let refusal: PaymentRefusal?

    @MainActor
    init(_ notices: TaskProviderNotices?, card: UUID?, refusal: PaymentRefusal?) {
        self.card = card
        self.refusal = refusal
        canContinue = notices?.canContinue == true
        offersAccounts = card != nil && canContinue && notices?.accounts()?.others.isEmpty == false
        autoContinueResetsAt = notices?.autoContinueResetsAt
        canAutoContinue = notices?.setAutoContinue != nil
        autoContinueRefusals = notices?.autoContinueRefusals ?? 0
        switchError = notices?.switchError
        movingAccount = notices?.movingAccount
        isArchived = notices?.unarchive != nil
        hostOffers = [notices?.hostAccounts != nil, notices?.hostUsageReset != nil, notices?.continueAfterReset != nil]
        account = card == nil && refusal == nil ? nil : notices?.account()
    }
}

private extension ConversationEarlierTurns {
    var isLocal: Bool {
        if case .local = self { return true }
        return false
    }
}
