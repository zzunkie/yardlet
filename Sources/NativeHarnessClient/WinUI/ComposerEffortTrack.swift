import UWP
import WinUI

@MainActor
final class ComposerEffortTrack {
    let view = Grid()
    let slider = Slider()
    var onPick: @MainActor (Int) -> Void = { _ in }
    var onDrag: @MainActor (Int?) -> Void = { _ in }
    private static let inset: Double = 8
    private static let height: Double = 22
    private static let dragStart: Double = 3
    private static let railColor = ThemeColor(light: .ink(0.085), dark: .paper(0.085))
    private static let stopColor = ThemeColor(light: .ink(0.24), dark: .paper(0.24))
    private static let edgeColor = ThemeColor(light: .ink(0.16), dark: .ink(0.3))
    private let rail = ComposerEffortTrack.bar(railColor)
    private let filled = ComposerEffortTrack.bar(WindowsTheme.accent)
    private let handle = Border()
    private let ring = Border()
    private let stops = Grid()
    private var count = 0
    private var selected: Int?
    private var press: (x: Double, isDragging: Bool)?
    private(set) var dragged: Int?
    private var isEnabled = true
    private var isFollowing = false

    init() {
        view.height = Self.height
        view.background = ComposerParts.clear
        handle.width = 16
        handle.height = 16
        handle.cornerRadius = ComposerParts.corners(8)
        handle.background = ComposerParts.white.brush
        handle.borderBrush = Self.edgeColor.brush
        handle.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        handle.horizontalAlignment = .left
        ring.cornerRadius = ComposerParts.corners(6)
        ring.borderBrush = WindowsTheme.text.brush
        ring.borderThickness = Thickness(left: 2, top: 2, right: 2, bottom: 2)
        ring.margin = Thickness(left: -4, top: -3, right: -4, bottom: -3)
        ring.visibility = .collapsed
        for part in [rail, filled, stops, handle, ring] as [FrameworkElement] {
            part.isHitTestVisible = false
            view.children.append(part)
        }
        prepareSlider()
        view.children.append(slider)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.draw() }
        handlePointer()
    }

    func show(count: Int, selected: Int?, name: String, isEnabled: Bool) {
        if !isEnabled { cancelDrag() }
        self.isEnabled = isEnabled
        self.selected = selected
        if count != self.count {
            cancelDrag()
            self.count = count
            stops.children.clear()
            for _ in 0..<count { stops.children.append(Self.stop()) }
        }
        isFollowing = true
        slider.maximum = Double(max(count - 1, 0))
        slider.value = Double(selected ?? 0)
        isFollowing = false
        slider.isEnabled = isEnabled
        let before = (try? AutomationProperties.getItemStatus(slider)) ?? ""
        if before != name {
            try? AutomationProperties.setItemStatus(slider, name)
            if !before.isEmpty, ComposerPickerParts.hasFocus(slider) { ScreenReader.say(name, from: slider) }
        }
        draw()
    }

    func showFocus(_ isShown: Bool) {
        ring.visibility = isShown && ComposerPickerParts.hasFocus(slider) ? .visible : .collapsed
    }

    func cancelDrag() {
        guard press != nil else { return }
        press = nil
        _ = try? view.releasePointerCaptures()
        drag(to: nil)
    }

    private func prepareSlider() {
        slider.minimum = 0
        slider.maximum = 0
        slider.stepFrequency = 1
        slider.smallChange = 1
        slider.largeChange = 1
        slider.minWidth = 0
        slider.minHeight = 0
        slider.isThumbToolTipEnabled = false
        slider.useSystemFocusVisuals = false
        slider.isHitTestVisible = false
        slider.opacity = 0
        try? AutomationProperties.setName(slider, L10n.string("Reasoning effort"))
        slider.valueChanged.addHandler { [weak self] _, _ in
            guard let self, !self.isFollowing else { return }
            self.onPick(Int(self.slider.value.rounded()))
        }
        slider.gotFocus.addHandler { [weak self] _, _ in self?.showFocus(self?.slider.focusState == .keyboard) }
        slider.lostFocus.addHandler { [weak self] _, _ in self?.ring.visibility = .collapsed }
    }

    private func handlePointer() {
        view.pointerPressed.addHandler { [weak self] _, args in
            guard let self, self.isEnabled, self.count > 0, let args, let point = try? args.getCurrentPoint(self.view),
                  point.properties.isLeftButtonPressed, (try? self.view.capturePointer(args.pointer)) == true else { return }
            self.press = (Double(point.position.x), false)
            args.handled = true
            _ = try? self.slider.focus(.pointer)
        }
        view.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let press = self.press, let args, let point = try? args.getCurrentPoint(self.view) else { return }
            args.handled = true
            let x = Double(point.position.x)
            guard press.isDragging || abs(x - press.x) >= Self.dragStart else { return }
            self.press?.isDragging = true
            self.drag(to: self.nearest(x))
        }
        view.pointerReleased.addHandler { [weak self] _, args in
            guard let self, self.press != nil, let args, let point = try? args.getCurrentPoint(self.view) else { return }
            args.handled = true
            let index = self.nearest(Double(point.position.x))
            self.cancelDrag()
            self.onPick(index)
        }
        view.pointerCaptureLost.addHandler { [weak self] _, _ in self?.cancelDrag() }
    }

    private func drag(to index: Int?) {
        guard index != dragged else { return }
        dragged = index
        draw()
        onDrag(index)
    }

    private var step: Double { count > 1 ? railWidth / Double(count - 1) : 0 }
    private var railWidth: Double { max(view.actualWidth - Self.inset * 2, 1) }

    private func nearest(_ x: Double) -> Int {
        ReasoningLevels.nearest(x, inset: Self.inset, step: step, count: count)
    }

    private func place(_ index: Int) -> Double {
        Self.inset + (count > 1 ? Double(index) * step : railWidth / 2)
    }

    private func draw() {
        guard view.actualWidth > 0 else { return }
        let shown = dragged ?? selected
        rail.width = railWidth
        filled.visibility = shown == nil ? .collapsed : .visible
        handle.visibility = filled.visibility
        if let shown {
            filled.width = max(place(shown) - Self.inset, 4)
            handle.margin = Thickness(left: place(shown) - 8, top: 0, right: 0, bottom: 0)
        }
        for index in 0..<count {
            guard let stop = stops.children.getAt(UInt32(index)) as? Border else { continue }
            stop.margin = Thickness(left: place(index) - 2, top: 0, right: 0, bottom: 0)
            stop.visibility = shown.map { index > $0 } ?? true ? .visible : .collapsed
        }
    }

    private static func bar(_ color: ThemeColor) -> Border {
        let bar = Border()
        bar.height = 4
        bar.cornerRadius = ComposerParts.corners(2)
        bar.background = color.brush
        bar.horizontalAlignment = .left
        bar.verticalAlignment = .center
        bar.margin = Thickness(left: inset, top: 0, right: 0, bottom: 0)
        return bar
    }

    private static func stop() -> Border {
        let stop = bar(stopColor)
        stop.width = 4
        return stop
    }
}
