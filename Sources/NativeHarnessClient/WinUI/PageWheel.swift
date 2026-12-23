import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class PageWheel {
    private let scroller: ScrollViewer
    private var last: (target: Double, turned: ContinuousClock.Instant)?

    init(_ scroller: ScrollViewer) {
        self.scroller = scroller
    }

    func turn(_ distance: Double) {
        let now = ContinuousClock.now
        let start = last.flatMap { now - $0.turned < .milliseconds(250) ? $0.target : nil } ?? scroller.verticalOffset
        let target = min(max(start + distance, 0), scroller.scrollableHeight)
        last = (target, now)
        _ = try? scroller.changeView(nil, target, nil, false)
    }
}
