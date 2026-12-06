import SwiftUI

private struct PauseTranscriptFollowingKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var pauseTranscriptFollowing: @MainActor @Sendable () -> Void {
        get { self[PauseTranscriptFollowingKey.self] }
        set { self[PauseTranscriptFollowingKey.self] = newValue }
    }
}

struct TranscriptScrollMetrics: Equatable {
    let height: CGFloat
    let viewport: CGSize
    let offset: CGFloat
    let distance: CGFloat

    func isUserMovement(from old: Self, interacting: Bool, positionedByUser: Bool, restoring: Bool) -> Bool {
        interacting || (positionedByUser && !restoring && old.height == height
            && old.viewport == viewport && abs(offset - old.offset) > 1)
    }
}

struct TranscriptScrollFollowState: Equatable {
    var isFollowing = true
    private(set) var isNearBottom = true

    var showsLatest: Bool { !isFollowing && !isNearBottom }

    mutating func observe(distance: CGFloat, userDriven: Bool) {
        isNearBottom = max(0, distance) <= 48
        if userDriven { isFollowing = isNearBottom }
    }

    mutating func pendingRequestsChanged(from old: Set<String>, to new: Set<String>) -> Bool {
        guard !new.isSubset(of: old) else { return false }
        isFollowing = true
        return true
    }
}

struct TranscriptTopLoading: Equatable {
    static let reach: CGFloat = 160

    private(set) var inFlight: String?
    private var isArmed = true

    mutating func readerBeganScrolling() {
        isArmed = true
    }

    mutating func shouldLoad(offset: CGFloat, userDriven: Bool, key: String?) -> Bool {
        if let inFlight, inFlight != key {
            self.inFlight = nil
            isArmed = false
        }
        if offset > Self.reach { isArmed = true }
        if offset > Self.reach * 4 { inFlight = nil }
        guard userDriven, let key, offset <= Self.reach, isArmed, inFlight == nil else { return false }
        inFlight = key
        isArmed = false
        return true
    }

    static func earlierItemsArrived(from old: [String], to new: [String]) -> Bool {
        guard let first = old.first, new.first != first, let index = new.firstIndex(of: first) else { return false }
        return index > 0
    }
}

struct TranscriptContinuedScroll: Equatable {
    static let pause: TimeInterval = 0.5

    private var lastMovement: Date?

    func goesOn(at now: Date) -> Bool {
        lastMovement.map { now.timeIntervalSince($0) <= Self.pause } ?? false
    }

    mutating func keptPlace(at now: Date) {
        lastMovement = now
    }

    mutating func end() {
        lastMovement = nil
    }

    mutating func continues(from old: TranscriptScrollMetrics, to new: TranscriptScrollMetrics, at now: Date) -> Bool {
        guard lastMovement != nil else { return false }
        guard goesOn(at: now) else {
            lastMovement = nil
            return false
        }
        guard old.height == new.height, old.viewport == new.viewport, abs(new.offset - old.offset) > 0.5
        else { return false }
        lastMovement = now
        return true
    }
}

@MainActor
final class TranscriptScrollBookkeeping {
    private(set) var isUserScrolling = false
    var arrivedUnderGesture: CGFloat = 0
    var continuedScroll = TranscriptContinuedScroll()
    var topLoading = TranscriptTopLoading()

    private var pendingPin: DispatchWorkItem?

    func phaseChanged(from old: ScrollPhase, to new: ScrollPhase, distance: CGFloat,
                      state: Binding<TranscriptScrollFollowState>, pinsGrowthToBottom: Bool,
                      readingTracker: TranscriptReadingTracker?, pinToBottom: @escaping () -> Void) {
        let wasUserScrolling = isUserScrolling
        isUserScrolling = new == .tracking || new == .interacting || new == .decelerating
        if (new == .tracking && old != .tracking) || (isUserScrolling && !wasUserScrolling) {
            topLoading.readerBeganScrolling()
        }
        if isUserScrolling { continuedScroll.end() }
        if new != .idle { cancelPin() }
        if isUserScrolling || (new == .idle && wasUserScrolling) {
            var observed = state.wrappedValue
            observed.observe(distance: distance - arrivedUnderGesture, userDriven: true)
            if state.wrappedValue != observed { state.wrappedValue = observed }
        }
        guard new == .idle, wasUserScrolling else { return }
        defer { arrivedUnderGesture = 0 }
        guard pinsGrowthToBottom, arrivedUnderGesture > 0, state.wrappedValue.isFollowing,
              readingTracker?.isRestoring != true else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingPin = nil
            guard !isUserScrolling, state.wrappedValue.isFollowing, readingTracker?.isRestoring != true else { return }
            pinToBottom()
        }
        pendingPin = work
        DispatchQueue.main.async(execute: work)
    }

    private func cancelPin() {
        pendingPin?.cancel()
        pendingPin = nil
    }

    func disappear() {
        cancelPin()
        isUserScrolling = false
        arrivedUnderGesture = 0
        continuedScroll.end()
    }
}

private let tracesScroll = ProcessInfo.processInfo.environment["NHC_SCROLL_TRACE"] != nil

struct TranscriptScrollFollowing<RequestID: Hashable>: ViewModifier {
    let latestRequestID: RequestID?
    @Binding var state: TranscriptScrollFollowState
    var readingPosition: TranscriptReadingPosition? = nil
    var readingTracker: TranscriptReadingTracker? = nil
    var readingItemIDs: [String] = []
    var pendingRequestIDs: Set<String> = []
    var readingAnchors: TranscriptReadingAnchors? = nil
    var pinsGrowthToBottom = false
    var loadEarlier: (() -> Void)? = nil
    var earlierKey: String? = nil
    var keepsPlaceAsEarlierItemsArrive = false
    var diagnosticID: String? = nil
    var onReturnToLatest: (() -> Void)? = nil
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var blankMonitor: ConversationBlankViewportMonitor? =
        ConversationBlankViewportLog.isEnabled ? ConversationBlankViewportMonitor() : nil
    @State private var scroll = TranscriptScrollBookkeeping()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .environment(\.pauseTranscriptFollowing, {
                readingTracker?.cancelRestoration()
                state.isFollowing = false
            })
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(state.isFollowing ? .bottom : nil, for: .sizeChanges)
            .defaultScrollAnchor(.top, for: .alignment)
            .onChange(of: latestRequestID) { _, _ in
                blankMonitor?.note("new latest turn")
                let wasFollowing = state.isFollowing
                readingTracker?.followLatest()
                state.isFollowing = true
                moveToLatest(wasFollowing: wasFollowing)
            }
            .onChange(of: pendingRequestIDs) { old, new in
                blankMonitor?.note("requests to answer changed")
                let wasFollowing = state.isFollowing
                guard state.pendingRequestsChanged(from: old, to: new) else { return }
                readingTracker?.followLatest()
                moveToLatest(wasFollowing: wasFollowing)
            }
            .onAppear {
                if let blankMonitor {
                    blankMonitor.conversationID = diagnosticID ?? "-"
                    blankMonitor.note("opened")
                    blankMonitor.observe(itemCount: readingItemIDs.count)
                }
                guard readingTracker?.resumes(record: readingPosition) != true else { return }
                state.isFollowing = readingPosition?.bookmark.followsLatest ?? true
                readingTracker?.start(record: readingPosition, itemIDs: readingItemIDs,
                                      startingAt: readingAnchors?.start(), resolve: readingAnchors?.resolve)
                applyRestoration(readingTracker?.request)
            }
            .onDisappear {
                scroll.disappear()
                readingTracker?.hide()
            }
            .onChange(of: readingItemIDs) { old, ids in
                let arrived = keepsPlaceAsEarlierItemsArrive && !state.isFollowing
                    && TranscriptTopLoading.earlierItemsArrived(from: old, to: ids)
                let place = arrived ? readingTracker?.placeToKeep() : nil
                if let blankMonitor {
                    blankMonitor.note(TranscriptTopLoading.earlierItemsArrived(from: old, to: ids)
                        ? "earlier turns arrived" : "turns changed (\(old.count) to \(ids.count))")
                    blankMonitor.observe(itemCount: ids.count)
                }
                readingTracker?.updateItems(ids, resolve: readingAnchors?.resolve)
                if let place, readingTracker?.isRestoring != true {
                    let now = Date()
                    if scroll.isUserScrolling || scroll.continuedScroll.goesOn(at: now) { scroll.continuedScroll.keptPlace(at: now) }
                    position.scrollTo(id: place.id, anchor: place.anchor)
                }
            }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0) { ids in
                readingTracker?.updateVisibleItems(ids)
                blankMonitor?.observe(visibleItems: ids.count)
                if tracesScroll { print("[trace] visible \(ids.count)") }
            }
            .onChange(of: readingTracker?.request) { _, request in applyRestoration(request) }
            .onChange(of: readingTracker?.anchorRevision) { _, _ in applyRestoration(readingTracker?.request) }
            .onScrollGeometryChange(for: TranscriptScrollMetrics.self) { geometry in
                TranscriptScrollMetrics(
                    height: geometry.contentSize.height,
                    viewport: geometry.containerSize,
                    offset: geometry.visibleRect.minY,
                    distance: max(0, geometry.contentSize.height - geometry.visibleRect.maxY)
                )
            } action: { old, new in
                let restoring = readingTracker?.isRestoring == true
                let readerScrolling = scroll.isUserScrolling
                    || (scroll.continuedScroll.continues(from: old, to: new, at: Date()) && !restoring)
                let userDriven = new.isUserMovement(from: old, interacting: readerScrolling,
                    positionedByUser: position.isPositionedByUser, restoring: restoring)
                if userDriven, state.isFollowing, new.height != old.height {
                    scroll.arrivedUnderGesture += max(0, new.distance - old.distance)
                }
                if new.distance <= 1 { scroll.arrivedUnderGesture = 0 }
                if new.viewport.width >= 80, new.viewport.height >= 60 {
                    state.observe(distance: new.distance - scroll.arrivedUnderGesture, userDriven: userDriven)
                }
                if !state.isFollowing { scroll.arrivedUnderGesture = 0 }
                if pinsGrowthToBottom, state.isFollowing, !userDriven, new.height != old.height, new.distance > 1,
                   readingTracker?.isRestoring != true {
                    position.scrollTo(edge: .bottom)
                    if tracesScroll { print("[trace] pin to bottom") }
                }
                if tracesScroll {
                    print("[trace] geometry \(old.offset)/\(old.height) -> \(new.offset)/\(new.height) dist \(new.distance) follow \(state.isFollowing) user \(userDriven)")
                }
                if let blankMonitor {
                    if userDriven {
                        blankMonitor.note("scrolled")
                    } else if new.height != old.height {
                        blankMonitor.note(String(format: "content height %.0f to %.0f", old.height, new.height))
                    } else if new.viewport != old.viewport {
                        blankMonitor.note(String(format: "viewport %.0fx%.0f", new.viewport.width, new.viewport.height))
                    }
                    blankMonitor.observe(new, isFollowing: state.isFollowing)
                }
                readingTracker?.observe(offset: new.offset, height: new.height, viewport: new.viewport,
                                        followsLatest: state.isFollowing, userDriven: userDriven)
                if let loadEarlier, new.viewport.height >= 60,
                   scroll.topLoading.shouldLoad(offset: new.offset, userDriven: readerScrolling, key: earlierKey) {
                    loadEarlier()
                }
            }
            .onScrollPhaseChange { old, new, context in
                scroll.phaseChanged(from: old, to: new,
                                    distance: context.geometry.contentSize.height - context.geometry.visibleRect.maxY,
                                    state: $state, pinsGrowthToBottom: pinsGrowthToBottom, readingTracker: readingTracker) {
                    [position = $position] in position.wrappedValue.scrollTo(edge: .bottom)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if state.showsLatest {
                    LatestResponseButton {
                        blankMonitor?.note("latest response")
                        readingTracker?.followLatest()
                        state.isFollowing = true
                        moveToLatest(wasFollowing: false, animation: ParityMotion.easeOut(reduceMotion: reduceMotion))
                    }
                }
            }
    }

    private func moveToLatest(wasFollowing: Bool, animation: Animation? = nil) {
        onReturnToLatest?()
        scroll.continuedScroll.end()
        withAnimation(animation) {
            if wasFollowing && state.isNearBottom {
                position.scrollTo(edge: .bottom)
            } else if let last = readingItemIDs.last {
                position.scrollTo(id: last, anchor: .bottom)
            } else {
                position.scrollTo(edge: .bottom)
            }
        }
    }

    private func applyRestoration(_ request: TranscriptRestoreRequest?) {
        if request != nil {
            blankMonitor?.note("restoring the reading place")
            scroll.continuedScroll.end()
        }
        switch request {
        case .anchor(let id):
            state.isFollowing = false
            position.scrollTo(id: id, anchor: .top)
        case .offset(let offset):
            state.isFollowing = false
            position.scrollTo(y: offset)
        case .latest:
            state.isFollowing = true
            position.scrollTo(edge: .bottom)
        case nil:
            if !state.isFollowing { position.isPositionedByUser = true }
        }
    }
}

struct LatestResponseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(L10n.string("Latest response"), systemImage: "arrow.down")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(ParityTheme.elevated, in: Capsule(style: .circular))
                .overlay { Capsule(style: .circular).stroke(ParityTheme.strongSeparator) }
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(L10n.string("Return to the latest response and follow new messages"))
        .padding(12)
    }
}
