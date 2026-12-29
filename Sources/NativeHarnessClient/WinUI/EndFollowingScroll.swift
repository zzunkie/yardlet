@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class EndFollowingScroll {
    let view = ScrollViewer()
    var isFollowing: Bool {
        get { hold.isResting }
        set {
            if newValue { hold.rest() } else { hold.leaveEnd() }
            tellFollowing()
        }
    }
    var followingChanged: @MainActor () -> Void = {}
    var earliest: @MainActor () -> String? = { nil }
    var loadEarlier: @MainActor () -> Void = {}
    var readerMoved: @MainActor () -> Void = {}
    private let content: FrameworkElement
    private let widest: Double?
    private var topLoading = TranscriptTopLoading()
    private var wasFollowing = true
    private lazy var page = HeldPage(view, holding: content, followsEnd: true) { [weak self] in
        self?.scrolled(byReader: $0, isMoving: $1)
    }
    private var hold: PageHold<[HeldSpot]> { page.hold }

    init(_ content: FrameworkElement, widest: Double? = nil) {
        self.content = content
        self.widest = widest
        view.horizontalScrollBarVisibility = .disabled
        view.content = content
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        content.pointerWheelChanged.addHandler { [weak self] _, _ in
            self?.topLoading.readerBeganScrolling()
            self?.hold.readerActs()
        }
        hold.takesHome(in: content)
    }

    func reset() {
        hold.begin()
        isFollowing = true
        topLoading = TranscriptTopLoading()
    }

    func change(from old: [String], to new: [String], _ draw: () -> Void) {
        let belowTop = view.scrollableHeight - view.verticalOffset
        if !isFollowing { hold.take() }
        let line = hold.line
        draw()
        if isFollowing {
            try? view.updateLayout()
            hold.scrollToEnd()
        } else if Self.earlierRowsArrived(from: old, to: new) {
            try? view.updateLayout()
            if !hold.keep(line) { hold.scroll(to: max(0, view.scrollableHeight - belowTop)) }
        }
        tellFollowing()
    }

    nonisolated static func earlierRowsArrived(from old: [String], to new: [String]) -> Bool {
        guard let first = old.first, let index = new.firstIndex(of: first) else { return false }
        return index > 0
    }

    func showEnd() {
        isFollowing = true
        hold.scrollToEnd()
    }

    func spot(among elements: [(id: String, element: FrameworkElement)]) -> (id: String, spot: HeldSpot)? {
        let line = view.verticalOffset
        var low = 0, high = elements.count
        while low < high {
            let middle = (low + high) / 2
            guard let top = top(of: elements[middle].element) else { return nil }
            if top <= line { low = middle + 1 } else { high = middle }
        }
        guard elements.indices.contains(max(0, low - 1)) else { return nil }
        let (id, element) = elements[max(0, low - 1)]
        guard element.actualHeight > 0, let top = top(of: element) else { return nil }
        return (id, HeldSpot(element: element, height: element.actualHeight, into: line - top))
    }

    func show(_ spot: HeldSpot) -> Bool {
        try? view.updateLayout()
        guard view.viewportHeight > 0, spot.element.actualHeight > 0, let top = top(of: spot.element) else { return false }
        hold.scroll(to: max(0, top + spot.rewrapped))
        tellFollowing()
        return true
    }

    private func top(of element: FrameworkElement) -> Double? {
        (try? element.transformToVisual(content)?.transformPoint(Point(x: 0, y: 0)).y).map(Double.init)
    }

    private func fit() {
        guard let widest, view.actualWidth > 0, min(widest, view.actualWidth) != content.width else { return }
        hold.columnChanges()
        content.width = min(widest, view.actualWidth)
    }

    private func tellFollowing() {
        guard isFollowing != wasFollowing else { return }
        wasFollowing = isFollowing
        followingChanged()
    }

    private func scrolled(byReader: Bool, isMoving: Bool) {
        topLoading.scrolled(byReader: byReader, goesOn: isMoving)
        tellFollowing()
        if byReader { readerMoved() }
        guard view.viewportHeight >= 60, let first = earliest(),
              topLoading.shouldLoad(offset: view.verticalOffset, userDriven: byReader, key: first) else { return }
        Task { @MainActor [weak self] in self?.loadEarlier() }
    }
}
