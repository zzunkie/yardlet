import WinUI

@MainActor
final class EndFollowingScroll {
    let view = ScrollViewer()
    var isFollowing = true {
        didSet { if isFollowing != oldValue { followingChanged() } }
    }
    var followingChanged: @MainActor () -> Void = {}
    var earliest: @MainActor () -> String? = { nil }
    var loadEarlier: @MainActor () -> Void = {}
    private let content: FrameworkElement
    private let widest: Double?
    private var scrollsItself = false
    private var lastSeen: (offset: Double, height: Double, viewport: Double)?
    private var topLoading = TranscriptTopLoading()

    init(_ content: FrameworkElement, widest: Double? = nil) {
        self.content = content
        self.widest = widest
        view.horizontalScrollBarVisibility = .disabled
        view.content = content
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        content.sizeChanged.addHandler { [weak self] _, _ in
            if self?.isFollowing == true { self?.scrollToEnd() }
        }
        view.viewChanged.addHandler { [weak self] _, args in self?.scrolled(isMoving: args?.isIntermediate == true) }
        content.pointerWheelChanged.addHandler { [weak self] _, _ in self?.topLoading.readerBeganScrolling() }
    }

    func reset() {
        isFollowing = true
        topLoading = TranscriptTopLoading()
        lastSeen = nil
    }

    func change(from old: [String], to new: [String], _ draw: () -> Void) {
        let belowTop = view.scrollableHeight - view.verticalOffset
        draw()
        if isFollowing {
            try? view.updateLayout()
            scrollToEnd()
        } else if Self.earlierRowsArrived(from: old, to: new) {
            try? view.updateLayout()
            scroll(to: max(0, view.scrollableHeight - belowTop))
        }
    }

    nonisolated static func earlierRowsArrived(from old: [String], to new: [String]) -> Bool {
        guard let first = old.first, let index = new.firstIndex(of: first) else { return false }
        return index > 0
    }

    func showEnd() {
        isFollowing = true
        scrollToEnd()
    }

    private func fit() {
        if let widest { content.width = min(widest, max(0, view.actualWidth)) }
        if isFollowing { scrollToEnd() }
    }

    private var isAtEnd: Bool { view.verticalOffset >= view.scrollableHeight - 48 }

    private func scrollToEnd() { scroll(to: view.scrollableHeight) }

    private func scroll(to offset: Double) {
        let target = min(offset, view.scrollableHeight)
        guard abs(target - view.verticalOffset) > 0.5 else { return }
        scrollsItself = true
        if (try? view.changeView(nil, target, nil, true)) != true { scrollsItself = false }
    }

    private func scrolled(isMoving: Bool) {
        let now = (offset: view.verticalOffset, height: view.extentHeight, viewport: view.viewportHeight)
        let moved = lastSeen.map {
            $0.height == now.height && $0.viewport == now.viewport && abs($0.offset - now.offset) > 1
        } ?? false
        lastSeen = now
        let byReader = moved && !scrollsItself
        if !isMoving { scrollsItself = false }
        if byReader { isFollowing = isAtEnd }
        guard now.viewport >= 60, let first = earliest(),
              topLoading.shouldLoad(offset: now.offset, userDriven: byReader, key: first) else { return }
        Task { @MainActor [weak self] in self?.loadEarlier() }
    }
}
