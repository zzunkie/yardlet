import UWP
import WinUI

@MainActor
final class SidePanelGrip {
    let view = Border()
    var width: @MainActor () -> Double = { 0 }
    var onDrag: @MainActor (Double) -> Void = { _ in }
    var onEnd: @MainActor () -> Void = {}
    var onReset: @MainActor () -> Void = {}
    var onStep: @MainActor (Double) -> Void {
        get { slider.onMove }
        set { slider.onMove = newValue }
    }
    var isEnabled = true {
        didSet { if !isEnabled { cancel() } }
    }
    private let area: UIElement
    private let line = Border()
    private let slider = DividerSlider(.horizontal, name: L10n.string("Resize side panel"))
    private var hasKeyboard = false
    private var start: (x: Double, width: Double)?

    init(in area: UIElement) {
        self.area = area
        view.width = Double(SidePanelWidth.divider)
        view.background = SidebarStyle.clear
        line.width = 1
        line.horizontalAlignment = .left
        let parts = Grid()
        for part in [line, slider.view] as [FrameworkElement] { parts.children.append(part) }
        view.child = parts
        drawLine()
        slider.onFocus = { [weak self] in
            self?.hasKeyboard = $0
            self?.drawLine()
        }
        handlePointer()
    }

    func follow(_ width: Double, in range: ClosedRange<Double>) {
        slider.follow(width, in: range)
    }

    private func drawLine() {
        line.background = (hasKeyboard ? WindowsTheme.accent : WindowsTheme.separator).brush
    }

    func cancel() {
        guard start != nil else { return }
        end()
        _ = try? view.releasePointerCaptures()
    }

    private func end() {
        drawLine()
        guard start != nil else { return }
        start = nil
        onEnd()
    }

    private func handlePointer() {
        view.pointerEntered.addHandler { [weak self] _, _ in
            guard let self, self.isEnabled else { return }
            self.line.background = WindowsTheme.strongSeparator.brush
            SidebarSplitter.showResizeCursor(.horizontal)
        }
        view.pointerExited.addHandler { [weak self] _, _ in
            guard let self, self.start == nil else { return }
            self.drawLine()
        }
        view.pointerPressed.addHandler { [weak self] _, args in
            guard let self, self.isEnabled, let args, let point = try? args.getCurrentPoint(self.area),
                  point.properties.isLeftButtonPressed, (try? self.view.capturePointer(args.pointer)) == true else { return }
            self.start = (Double(point.position.x), self.width())
            args.handled = true
        }
        view.pointerMoved.addHandler { [weak self] _, args in
            guard let self, self.isEnabled, let args else { return }
            SidebarSplitter.showResizeCursor(.horizontal)
            guard let start = self.start, let point = try? args.getCurrentPoint(self.area) else { return }
            args.handled = true
            let moved = Double(point.position.x) - start.x
            if moved != 0 { self.onDrag(start.width - moved) }
        }
        view.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let args, self.start != nil else { return }
            self.cancel()
            args.handled = true
        }
        view.pointerCaptureLost.addHandler { [weak self] _, _ in self?.end() }
        view.doubleTapped.addHandler { [weak self] _, args in
            guard let self, self.isEnabled else { return }
            args?.handled = true
            self.onReset()
        }
    }
}
