import UWP
import WinUI

@MainActor
final class DividerSlider {
    let view = Slider()
    var onMove: @MainActor (Double) -> Void = { _ in }
    var onFocus: @MainActor (Bool) -> Void = { _ in }
    private var shown: (value: Double, range: ClosedRange<Double>)?
    private var isFollowing = false
    private static let step: Double = 30

    init(_ axis: SplitAxis, name: String, growsForward: Bool = false) {
        let isAcross = axis == .horizontal
        view.orientation = isAcross ? .horizontal : .vertical
        view.isDirectionReversed = isAcross != growsForward
        view.smallChange = Self.step
        view.largeChange = Self.step
        view.isThumbToolTipEnabled = false
        view.useSystemFocusVisuals = false
        view.isHitTestVisible = false
        view.opacity = 0
        view.minWidth = 0
        view.minHeight = 0
        try? AutomationProperties.setName(view, name)
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, !ComposerKeys.isControlDown, !ComposerKeys.isAltDown else { return }
            switch args.key {
            case isAcross ? .left : .up: self.step(by: growsForward ? -Self.step : Self.step)
            case isAcross ? .right : .down: self.step(by: growsForward ? Self.step : -Self.step)
            default: return
            }
            args.handled = true
        }
        view.valueChanged.addHandler { [weak self] _, _ in
            guard let self, !self.isFollowing else { return }
            self.onMove(self.view.value)
        }
        view.gotFocus.addHandler { [weak self] _, _ in self?.onFocus(true) }
        view.lostFocus.addHandler { [weak self] _, _ in self?.onFocus(false) }
    }

    static func isDivider(_ slider: Slider) -> Bool { slider.opacity == 0 }

    func follow(_ value: Double, in range: ClosedRange<Double>) {
        guard shown?.value != value || shown?.range != range else { return }
        shown = (value, range)
        isFollowing = true
        view.minimum = range.lowerBound
        view.maximum = range.upperBound
        view.value = value
        isFollowing = false
    }

    private func step(by change: Double) {
        guard let shown else { return }
        let next = min(max(shown.range.lowerBound, shown.value + change), shown.range.upperBound)
        if next != shown.value { onMove(next) }
    }
}
