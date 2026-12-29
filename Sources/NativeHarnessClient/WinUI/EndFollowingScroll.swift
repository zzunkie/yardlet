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
    private let content: FrameworkElement
    private let widest: Double?
    private var topLoading = TranscriptTopLoading()
    private var wasFollowing = true
    private lazy var page = HeldPage(view, holding: content, followsEnd: true) { [weak self] in self?.scrolled(byReader: $0) }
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

    private func scrolled(byReader: Bool) {
        tellFollowing()
        guard view.viewportHeight >= 60, let first = earliest(),
              topLoading.shouldLoad(offset: view.verticalOffset, userDriven: byReader, key: first) else { return }
        Task { @MainActor [weak self] in self?.loadEarlier() }
    }
}
