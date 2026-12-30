import AppKit
import SwiftUI

struct ConversationRowList: NSViewRepresentable {
    let rowIDs: [String]
    let part: (String) -> ConversationRowPart
    let row: (Int) -> ConversationTurnHost
    let renderState: ConversationRenderState
    @Binding var scrollState: TranscriptScrollFollowState
    let latestRequestID: String?
    let pendingRequestIDs: Set<String>
    let readingTracker: TranscriptReadingTracker
    let loadEarlier: (() -> Void)?
    let earlierKey: String?
    let onReturnToLatest: () -> Void
    let target: ConversationRowTarget?
    let scroller: ConversationRowListScroller
    var marks: ConversationMarkTracker? = nil

    func makeCoordinator() -> ConversationRowListController { ConversationRowListController() }

    func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator
        context.environment.taskSurfacePresence?.register(controller)
        scroller.controller = controller
        return controller.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        scroller.controller = context.coordinator
        context.coordinator.update(self, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: ConversationRowListController) {
        coordinator.dismantle()
    }
}

@MainActor
final class ConversationRowListScroller {
    fileprivate weak var controller: ConversationRowListController?

    init() {}

    func scrollToLatest() {
        controller?.followLatest()
    }

    func pauseFollowing() {
        controller?.pauseFollowing()
    }

    func restore(_ request: TranscriptRestoreRequest?) {
        controller?.restore(request)
    }
}

struct ConversationRowTarget: Equatable {
    enum Placement: Equatable {
        case center
        case top
    }

    let rowID: String
    let placement: Placement
    var animated = false
    let token: Int
    var itemID: String? = nil
    var clearance: CGFloat = 0
}

final class ConversationRowListScrollView: NSScrollView {
    var onReaderBeganScrolling: () -> Void = {}
    var onReaderEndedScrolling: () -> Void = {}
    var isLiveScrolling: Bool { isTracking || isPaging }
    private var isTracking = false
    private var isPaging = false
    private var pagingSteps = 0
    private var lastReaderMovement: TimeInterval = 0
    private var wheelMonitor: Any?
    private var takesGesture: Bool?

    var isReaderScrolling: Bool {
        isLiveScrolling || ProcessInfo.processInfo.systemUptime - lastReaderMovement < 0.2
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: self)
        center.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: self)
        center.addObserver(self, selector: #selector(liveScrolled), name: NSScrollView.didLiveScrollNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        wheelMonitor = nil
        guard window != nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            let handsOn = MainActor.assumeIsolated { event.window !== self.window || self.handsOn(event) }
            return handsOn ? event : nil
        }
    }

    func handsOn(_ event: NSEvent) -> Bool {
        guard let window, let document = documentView else { return true }
        let isNewGesture = event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if isNewGesture { takesGesture = nil }
        if takesGesture == true {
            scrollWheel(with: event)
            return event.phase == .ended || event.phase == .cancelled
        }
        guard takesGesture == nil, bounds.contains(convert(event.locationInWindow, from: nil)),
              let hit = window.contentView?.hitTest(event.locationInWindow), hit.isDescendant(of: document),
              let inner = hit.enclosingScrollView, inner !== self else { return true }
        if event.phase == .began {
            scrollWheel(with: event)
            return true
        }
        guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return true }
        takesGesture = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
        guard takesGesture == true else { return true }
        scrollWheel(with: event)
        return false
    }

    @objc private func liveScrollStarted() {
        isTracking = true
        onReaderBeganScrolling()
    }

    @objc private func liveScrollEnded() {
        isTracking = false
        endedScrolling()
    }

    @objc private func liveScrolled() {
        readerMoved()
        guard isPaging else { return }
        pagingSteps += 1
        endPagingOnceItRests()
    }

    private func endedScrolling() {
        guard !isLiveScrolling else { return }
        readerMoved()
        onReaderEndedScrolling()
    }

    private func readerMoved() {
        lastReaderMovement = ProcessInfo.processInfo.systemUptime
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty && !isReaderScrolling) {
            onReaderBeganScrolling()
        }
        readerMoved()
        super.scrollWheel(with: event)
    }

    override func scrollPageUp(_ sender: Any?) { page(up: true) }
    override func scrollPageDown(_ sender: Any?) { page(up: false) }
    override func pageUp(_ sender: Any?) { page(up: true) }
    override func pageDown(_ sender: Any?) { page(up: false) }
    override func scrollLineUp(_ sender: Any?) { readerScroll(by: -verticalLineScroll) }
    override func scrollLineDown(_ sender: Any?) { readerScroll(by: verticalLineScroll) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { readerScroll(toY: 0) }
    override func scrollToEndOfDocument(_ sender: Any?) { readerScroll(toY: .greatestFiniteMagnitude) }

    private func page(up: Bool) {
        if !isReaderScrolling { onReaderBeganScrolling() }
        readerMoved()
        let wasTracking = isTracking
        isPaging = true
        if up { super.pageUp(nil) } else { super.pageDown(nil) }
        isTracking = wasTracking
        endPagingOnceItRests()
    }

    private func endPagingOnceItRests() {
        let steps = pagingSteps
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, isPaging, pagingSteps == steps else { return }
            isPaging = false
            endedScrolling()
        }
    }

    private func readerScroll(by delta: CGFloat) {
        readerScroll(toY: contentView.bounds.minY + delta)
    }

    private func readerScroll(toY y: CGFloat) {
        guard let document = documentView else { return }
        if !isReaderScrolling { onReaderBeganScrolling() }
        readerMoved()
        let target = min(max(0, y), max(0, document.frame.height - contentView.bounds.height))
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: target))
        reflectScrolledClipView(contentView)
    }
}

final class ConversationRowCell: NSView {
    private(set) var content: NSView?
    var rowID: String?

    override var isFlipped: Bool { true }

    func show(_ view: NSView) {
        guard content !== view else { return }
        detach()
        view.removeFromSuperview()
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        content = view
        addSubview(view)
    }

    func detach() {
        if let content, content.superview === self { content.removeFromSuperview() }
        content = nil
    }
}

private final class ConversationRowsView: ConversationPressSurface {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
}

@MainActor
enum ConversationAssistiveReading {
    static let didChange = Notification.Name("ConversationAssistiveReadingDidChange")
    static var isOn: () -> Bool = {
        NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
    }

    private static var observations: [NSKeyValueObservation] = []

    static func watch() {
        guard observations.isEmpty else { return }
        let changed: @Sendable (NSWorkspace, NSKeyValueObservedChange<Bool>) -> Void = { _, _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
        }
        observations = [
            NSWorkspace.shared.observe(\.isVoiceOverEnabled, changeHandler: changed),
            NSWorkspace.shared.observe(\.isSwitchControlEnabled, changeHandler: changed)
        ]
    }
}

@MainActor
final class ConversationRowListController: NSObject {
    static let overscan: CGFloat = 1

    let scrollView: ConversationRowListScrollView
    private let rowsView = ConversationRowsView()
    private var parent: ConversationRowList?
    private var environment = EnvironmentValues()
    private var measuredContent: [String: CGFloat] = [:]
    private var geometry = ConversationRowGeometry()
    private var hostings: [String: ConversationTurnHosting] = [:]
    private var cells: [String: ConversationRowCell] = [:]
    private var freeCells: [ConversationRowCell] = []
    private var idsInView: [String] = []
    private var readsEveryRow = false
    private var followState = TranscriptScrollFollowState()
    private var written: TranscriptScrollFollowState?
    private var lastLatestRequestID: String?
    private var lastPendingRequestIDs: Set<String> = []
    private var pendingPlace: Place?
    private var lastTargetToken: Int?
    private var hasStarted = false
    private var isDismantled = false
    private var topLoading = TranscriptTopLoading()
    private var adjusting = 0
    private var animatedScrolls = 0
    typealias ScrollAnimation = @MainActor (NSClipView, NSPoint, @escaping @MainActor @Sendable () -> Void) -> Bool
    private let animateScroll: ScrollAnimation
    private var pendingResizes = Set<String>()
    private var lastSize = CGSize.zero
    private var lastSeen: (visible: CGRect, height: CGFloat)?
    private var arrivedUnderGesture: CGFloat = 0
    private var isUpdating = false
    private weak var marks: ConversationMarkTracker?
    private var itemJump: (rowID: String, itemID: String, clearance: CGFloat)?

    static func columnWidth(in width: CGFloat) -> CGFloat {
        ParityTheme.conversationColumnWidth(in: width)
    }

    private var columnSpan: CGFloat {
        ParityTheme.conversationSpan(outer: scrollView.bounds.width, inner: rowsView.bounds.width)
    }

    init(scrollView: ConversationRowListScrollView = ConversationRowListScrollView(),
         animateScroll: @escaping ScrollAnimation = ConversationRowListController.animateIfVisible) {
        self.scrollView = scrollView
        self.animateScroll = animateScroll
        super.init()
        scrollView.documentView = rowsView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        rowsView.setAccessibilityElement(false)
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification,
                           object: scrollView.contentView)
        center.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification,
                           object: scrollView.contentView)
        scrollView.onReaderBeganScrolling = { [weak self] in self?.topLoading.readerBeganScrolling() }
        scrollView.onReaderEndedScrolling = { [weak self] in self?.readerEndedScrolling() }
        ConversationAssistiveReading.watch()
        readsEveryRow = ConversationAssistiveReading.isOn()
        center.addObserver(self, selector: #selector(assistiveReadingChanged), name: ConversationAssistiveReading.didChange,
                           object: nil)
    }

    @objc private func assistiveReadingChanged() {
        readsEveryRow = ConversationAssistiveReading.isOn()
        change(refresh: true) {}
    }

    private enum Place {
        case row(String, ConversationRowTarget.Placement, animated: Bool, itemID: String? = nil, clearance: CGFloat = 0)
        case offset(CGFloat)
    }

    func update(_ timeline: ConversationRowList, environment: EnvironmentValues) {
        guard !isDismantled else { return }
        parent = timeline
        timeline.readingTracker.rowFrame = { [weak self] id in self?.contentFrame(ofRowID: id) }
        var environment = environment
        if let tracker = timeline.marks {
            environment.conversationMarkTracker = tracker
            if marks !== tracker {
                marks = tracker
                tracker.requery = { [weak self] in self?.reportMarks() }
            }
        }
        self.environment = environment
        if let written, timeline.scrollState == written { self.written = nil }
        if written == nil { followState = timeline.scrollState }
        isUpdating = true
        defer { isUpdating = false }
        let ids = timeline.rowIDs
        change(refresh: true) {
            if ids != geometry.ids {
                let kept = Set(ids)
                for (id, hosting) in hostings where !kept.contains(id) {
                    hosting.relinquish(holder: self)
                    DeferredHostingRelease.enqueue(hosting)
                    hostings[id] = nil
                    measuredContent[id] = nil
                }
                let leads = ids.indices.map { index in
                    index == 0 ? ConversationLayout.topPadding : timeline.part(ids[index]).continuesTurn
                        ? ConversationLayout.itemSpacing : ConversationLayout.turnSpacing
                }
                let heights = ids.indices.map { index in
                    leads[index] + (measuredContent[ids[index]] ?? 240)
                        + (index == ids.count - 1 ? ConversationLayout.bottomPadding : 0)
                }
                geometry.setRows(ids, heights: heights, leads: leads)
            }
        }
        if let target = timeline.target, target.token != lastTargetToken {
            lastTargetToken = target.token
            go(to: .row(target.rowID, target.placement, animated: target.animated, itemID: target.itemID,
                        clearance: target.clearance))
        }

        if !hasStarted {
            hasStarted = true
            lastLatestRequestID = timeline.latestRequestID
            lastPendingRequestIDs = timeline.pendingRequestIDs
            return
        }
        if timeline.latestRequestID != lastLatestRequestID {
            lastLatestRequestID = timeline.latestRequestID
            followLatest()
        }
        if timeline.pendingRequestIDs != lastPendingRequestIDs {
            var state = followState
            let moves = state.pendingRequestsChanged(from: lastPendingRequestIDs, to: timeline.pendingRequestIDs)
            lastPendingRequestIDs = timeline.pendingRequestIDs
            if moves {
                writeState(state)
                afterUpdate { timeline.readingTracker.followLatest() }
                scrollToEnd()
            }
        }
    }

    func dismantle() {
        guard !isDismantled else { return }
        isDismantled = true
        NotificationCenter.default.removeObserver(self)
        for hosting in hostings.values {
            hosting.relinquish(holder: self)
            DeferredHostingRelease.enqueue(hosting)
        }
        for cell in cells.values {
            DeferredHostingRelease.enqueue {
                cell.detach()
                cell.removeFromSuperview()
            }
        }
        cells = [:]
        freeCells = []
        pendingResizes.removeAll()
        hostings = [:]
        parent?.readingTracker.hide()
        parent?.readingTracker.rowFrame = nil
        parent = nil
    }

    func restore(_ request: TranscriptRestoreRequest?) {
        switch request {
        case let .anchor(id):
            setFollowing(false)
            go(to: .row(id, .top, animated: false))
        case let .offset(y):
            setFollowing(false)
            go(to: .offset(y))
        case .latest:
            pendingPlace = nil
            itemJump = nil
            setFollowing(true)
            scrollToEnd()
        case nil:
            break
        }
    }

    private func go(to place: Place) {
        pendingPlace = place
        itemJump = nil
        goToPendingPlace()
    }

    private func goToPendingPlace() {
        guard let place = pendingPlace, scrollView.contentView.bounds.width >= 80 else { return }
        let viewport = scrollView.contentView.bounds.height
        switch place {
        case let .row(id, placement, animated, itemID, clearance):
            guard let index = geometry.index(of: id) else { return }
            pendingPlace = nil
            itemJump = placement == .top ? itemID.map { (id, $0, clearance) } : nil
            change { _ = measure(index) }
            let frame = contentFrame(ofRow: index)
            let y = placement == .center ? frame.midY - viewport / 2 : top(of: frame, itemID: itemID) - clearance
            scroll(toY: y, animated: animated) { [weak self] in
                guard let self, let frame = contentFrame(ofRowID: id) else { return }
                let corrected = placement == .center ? frame.midY - scrollView.contentView.bounds.height / 2
                    : top(of: frame, itemID: itemID) - clearance
                scroll(toY: corrected)
            }
        case let .offset(y):
            pendingPlace = nil
            scroll(toY: y)
        }
    }

    private func top(of frame: CGRect, itemID: String?) -> CGFloat {
        frame.minY + (itemID.flatMap { marks?.span(of: $0)?.lowerBound } ?? 0)
    }

    func pauseFollowing() {
        pendingPlace = nil
        itemJump = nil
        setFollowing(false)
    }

    func followLatest() {
        afterUpdate { [weak self] in
            self?.parent?.onReturnToLatest()
            self?.parent?.readingTracker.followLatest()
            self?.setFollowing(true)
        }
        var state = followState
        state.isFollowing = true
        followState = state
        pendingPlace = nil
        itemJump = nil
        scrollToEnd()
    }

    private func afterUpdate(_ body: @escaping @MainActor () -> Void) {
        guard isUpdating else { return body() }
        DispatchQueue.main.async { body() }
    }

    private func hosting(for id: String) -> ConversationTurnHosting {
        if let hosting = hostings[id] { return hosting }
        let hosting = parent?.renderState.hosting(for: id, holder: self) ?? ConversationTurnHosting(turnID: id)
        hosting.onResize = { [weak self] in self?.rowResized(id) }
        hostings[id] = hosting
        return hosting
    }

    private func gap(_ index: Int) -> CGFloat {
        geometry.leads[index]
    }

    private func bottom(_ index: Int) -> CGFloat {
        index == geometry.count - 1 ? ConversationLayout.bottomPadding : 0
    }

    @discardableResult
    private func measure(_ index: Int) -> Bool {
        guard let parent else { return false }
        let id = geometry.ids[index]
        let hosting = hosting(for: id)
        hosting.show(parent.row(index), environment: environment)
        let height = hosting.size(forWidth: Self.columnWidth(in: columnSpan)).height
        measuredContent[id] = height
        let total = gap(index) + height + bottom(index)
        guard total != geometry.heights[index] else { return false }
        geometry.setHeight(total, ofRow: index)
        return true
    }

    private func contentFrame(ofRowID id: String) -> CGRect? {
        guard let index = geometry.index(of: id), rowsView.bounds.width >= 80 else { return nil }
        return contentFrame(ofRow: index)
    }

    private func contentFrame(ofRow index: Int) -> CGRect {
        let span = columnSpan
        let width = Self.columnWidth(in: span)
        let top = geometry.top(ofRow: index) + gap(index)
        return CGRect(x: ((span - width) / 2).rounded(.down), y: top, width: width,
                      height: max(0, geometry.bottom(ofRow: index) - bottom(index) - top))
    }

    private func change(scales: Bool = false, refresh: Bool = false, scrolling: Bool = false, _ body: () -> Void) {
        guard !isDismantled else { return }
        adjusting += 1
        let clip = scrollView.contentView
        let before = clip.bounds.minY
        let endBefore = geometry.contentHeight
        let holdsForGesture = followState.isFollowing && scrollView.isLiveScrolling
        let atEnd = geometry.distanceFromEnd(offset: before, viewportHeight: clip.bounds.height) <= 1
        let pinsEnd = scrolling ? atEnd : followState.isFollowing
        let anchor = geometry.anchor(offset: before, following: pinsEnd && !holdsForGesture)
        body()
        let viewport = clip.bounds.height
        var visited = IndexSet()
        func prepare(at offset: CGFloat) -> Bool {
            guard viewport > 0, Self.columnWidth(in: columnSpan) >= 80 else { return false }
            let near = nearRows(offset: offset, viewport: viewport)
            var needed = IndexSet(integersIn: near)
            for row in heldRows(besides: near) where cells[geometry.ids[row]] != nil { needed.insert(row) }
            needed.subtract(visited)
            for row in geometry.nearestFirst(needed, to: offset..<(offset + viewport), fromEnd: anchor == .end) {
                visited.insert(row)
                guard refresh || cells[geometry.ids[row]] == nil else { continue }
                if measure(row) { return true }
            }
            return false
        }

        var placeAnchor = !scrolling
        while true {
            let offset = placeAnchor ? geometry.offset(for: anchor, viewportHeight: viewport, scales: scales, fallback: before)
                : clip.bounds.minY
            if prepare(at: offset) {
                placeAnchor = true
                continue
            }
            if placeAnchor {
                if rowsView.frame.height != geometry.contentHeight {
                    rowsView.setFrameSize(NSSize(width: rowsView.frame.width, height: geometry.contentHeight))
                }
                scroll(toY: offset)
            }
            if clip.bounds.minY == offset || !prepare(at: clip.bounds.minY) { break }
            placeAnchor = true
        }
        let height = geometry.contentHeight
        if holdsForGesture { arrivedUnderGesture += max(0, height - endBefore) }
        tile()
        adjusting -= 1
        if scrolling { return }
        if lastSeen?.visible != clip.bounds || lastSeen?.height != height {
            reportScroll()
        }
        goToPendingPlace()
    }

    private func nearRows(offset: CGFloat, viewport: CGFloat) -> Range<Int> {
        guard viewport > 0, Self.columnWidth(in: columnSpan) >= 80 else { return 0..<0 }
        let margin = viewport * Self.overscan
        return readsEveryRow ? 0..<geometry.count
            : geometry.rows(from: offset - margin, to: offset + viewport + margin)
    }

    private func tile() {
        let visible = scrollView.contentView.bounds
        let near = nearRows(offset: visible.minY, viewport: visible.height)
        let held = heldRows(besides: near)
        for (id, cell) in cells where !(geometry.index(of: id).map { near.contains($0) || held.contains($0) } ?? false) {
            cell.detach()
            cell.removeFromSuperview()
            cell.rowID = nil
            cells[id] = nil
            freeCells.append(cell)
        }
        for row in near {
            let id = geometry.ids[row]
            guard let hosting = hostings[id] else { continue }
            let cell = cells[id] ?? {
                let cell = freeCells.popLast() ?? ConversationRowCell()
                cells[id] = cell
                return cell
            }()
            let frame = contentFrame(ofRow: row)
            if cell.frame != frame { cell.frame = frame }
            if cell.content == nil {
                cell.rowID = id
                cell.show(hosting.controller.view)
                rowsView.addSubview(cell)
            }
        }
        for row in held {
            guard let cell = cells[geometry.ids[row]] else { continue }
            let frame = contentFrame(ofRow: row)
            if cell.frame != frame { cell.frame = frame }
        }
        let inView = geometry.rows(from: visible.minY, to: visible.maxY).map { geometry.ids[$0] }
        if inView != idsInView, visible.height >= 60 {
            idsInView = inView
            parent?.readingTracker.updateVisibleItems(inView)
        }
    }

    private func heldRows(besides near: Range<Int>) -> IndexSet {
        var held = IndexSet()
        if !geometry.isEmpty { held.insert(geometry.count - 1) }
        if let responder = scrollView.window?.firstResponder as? NSView, let row = row(holding: responder) {
            held.insert(row)
        }
        let selected = ConversationSelection.heldViews.compactMap(row(holding:))
        if let first = selected.min(), let last = selected.max() { held.insert(integersIn: first...last) }
        held.remove(integersIn: near)
        return held
    }

    private func row(holding view: NSView) -> Int? {
        var current: NSView? = view
        while let candidate = current, candidate !== rowsView {
            if let cell = candidate as? ConversationRowCell { return cell.rowID.flatMap(geometry.index(of:)) }
            current = candidate.superview
        }
        return nil
    }

    private func rowResized(_ id: String) {
        if isUpdating || adjusting > 0 {
            if pendingResizes.isEmpty { schedulePendingResizes() }
            pendingResizes.insert(id)
            return
        }
        guard cells[id] != nil, let index = geometry.index(of: id) else { return }
        change { _ = measure(index) }
    }

    private func schedulePendingResizes() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !pendingResizes.isEmpty else { return }
            guard !isUpdating, adjusting == 0 else { return schedulePendingResizes() }
            let rows = pendingResizes
            pendingResizes.removeAll()
            change {
                for id in rows where cells[id] != nil {
                    if let index = geometry.index(of: id) { measure(index) }
                }
            }
        }
    }

    private func setFollowing(_ following: Bool) {
        guard followState.isFollowing != following else { return }
        var state = followState
        state.isFollowing = following
        writeState(state)
    }

    private func writeState(_ state: TranscriptScrollFollowState) {
        guard followState != state || written != nil else { return }
        followState = state
        written = state
        guard let parent else { return }
        afterUpdate { parent.$scrollState.wrappedValue = state }
    }

    @objc private func boundsChanged() {
        guard animatedScrolls == 0, adjusting == 0 else { return }
        let oldBounds = scrollView.contentView.bounds
        let moved = lastSeen.map {
            $0.height == geometry.contentHeight && $0.visible.size == oldBounds.size && abs($0.visible.minY - oldBounds.minY) > 1
        } ?? false
        change(scrolling: true) {}
        reportScroll(moved: moved, readerScrolled: scrollView.isReaderScrolling)
    }

    private func reportScroll(moved: Bool = false, readerScrolled: Bool = false) {
        let visible = scrollView.contentView.bounds
        let height = geometry.contentHeight
        lastSeen = (visible, height)
        guard let parent, visible.width >= 80, visible.height >= 60 else { return }
        let distance = geometry.distanceFromEnd(offset: visible.minY, viewportHeight: visible.height)
        if distance <= 1 { arrivedUnderGesture = 0 }
        let userDriven = readerScrolled || (animatedScrolls == 0 && moved)
        if userDriven {
            pendingPlace = nil
            itemJump = nil
        }
        var state = followState
        state.observe(distance: distance - arrivedUnderGesture, userDriven: userDriven)
        if !state.isFollowing { arrivedUnderGesture = 0 }
        writeState(state)
        parent.readingTracker.observe(offset: visible.minY, height: height, viewport: visible.size,
                                      followsLatest: state.isFollowing, userDriven: userDriven)
        if let loadEarlier = parent.loadEarlier,
           topLoading.shouldLoad(offset: visible.minY, userDriven: readerScrolled, key: parent.earlierKey) {
            DispatchQueue.main.async { loadEarlier() }
        }
        reportMarks()
    }

    private func reportMarks() {
        guard let marks, !isDismantled else { return }
        if let jump = itemJump, animatedScrolls == 0, adjusting == 0, marks.span(of: jump.itemID) != nil,
           let frame = contentFrame(ofRowID: jump.rowID) {
            let target = min(max(0, top(of: frame, itemID: jump.itemID) - jump.clearance),
                             geometry.maximumOffset(viewportHeight: scrollView.contentView.bounds.height))
            if abs(scrollView.contentView.bounds.minY - target) >= 0.5 { return scroll(toY: target) }
        }
        let visible = scrollView.contentView.bounds
        guard visible.width >= 80, visible.height >= 60 else { return }
        let distance = geometry.distanceFromEnd(offset: visible.minY, viewportHeight: visible.height)
        marks.observe(geometry, top: visible.minY, bottom: visible.maxY, atEnd: distance <= 1,
                      deferred: isUpdating || adjusting > 0)
    }

    private func readerEndedScrolling() {
        defer { arrivedUnderGesture = 0 }
        if followState.isFollowing, arrivedUnderGesture > 0 { scrollToEnd() }
    }

    @objc private func frameChanged() {
        let size = scrollView.contentView.bounds.size
        guard size != lastSize else { return }
        let widthChanged = size.width != lastSize.width
        lastSize = size
        if rowsView.frame.width != size.width {
            rowsView.setFrameSize(NSSize(width: size.width, height: rowsView.frame.height))
        }
        change(scales: widthChanged, refresh: widthChanged) {}
    }

    private func scrollToEnd() {
        scroll(toY: geometry.maximumOffset(viewportHeight: scrollView.contentView.bounds.height))
    }

    private func scroll(toY y: CGFloat, animated: Bool = false, completion: (@MainActor @Sendable () -> Void)? = nil) {
        let clip = scrollView.contentView
        let target = min(max(0, y), geometry.maximumOffset(viewportHeight: clip.bounds.height))
        guard abs(clip.bounds.minY - target) >= 0.5 else {
            completion?()
            return
        }
        if animated {
            animatedScrolls += 1
            if animateScroll(clip, NSPoint(x: 0, y: target), { [weak self] in
                guard let self else { return }
                animatedScrolls -= 1
                guard animatedScrolls == 0, parent != nil else { return }
                scrollView.reflectScrolledClipView(clip)
                change(scrolling: true) {}
                reportScroll()
                completion?()
            }) { return }
            animatedScrolls -= 1
        }
        adjusting += 1
        clip.scroll(to: NSPoint(x: 0, y: target))
        scrollView.reflectScrolledClipView(clip)
        adjusting -= 1
        if adjusting == 0 {
            change(scrolling: true) {}
            reportScroll()
        }
        completion?()
    }

    private static func animateIfVisible(_ clip: NSClipView, to origin: NSPoint,
                                         completion: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              clip.window?.occlusionState.contains(.visible) == true else { return false }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(origin)
        } completionHandler: {
            MainActor.assumeIsolated { completion() }
        }
        return true
    }
}
