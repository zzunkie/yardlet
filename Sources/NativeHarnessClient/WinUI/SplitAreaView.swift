import Foundation
import UWP
import WinUI

@MainActor
final class SplitAreaView {
    private indirect enum Shape: Equatable {
        case pane(UUID)
        case branch(SplitAxis, [Shape])

        init(_ node: SplitNode) {
            switch node {
            case let .pane(pane): self = .pane(pane.id)
            case let .branch(axis, children, _): self = .branch(axis, children.map(Shape.init))
            }
        }
    }

    let view = Grid()
    var onResize: @MainActor (_ path: [Int], _ fractions: [Double]) -> Void = { _, _ in }
    private var shape: Shape?
    private var branches: [[Int]: SplitBranch] = [:]

    func show(_ node: SplitNode, panes: [UUID: FrameworkElement]) {
        let next = Shape(node)
        if next != shape {
            clear()
            shape = next
            if let element = build(node, path: [], panes: panes) { view.children.append(element) }
        }
        size(node, path: [])
    }

    func clear() {
        shape = nil
        view.children.clear()
        for branch in branches.values { branch.clear() }
        branches = [:]
    }

    private func build(_ node: SplitNode, path: [Int], panes: [UUID: FrameworkElement]) -> FrameworkElement? {
        switch node {
        case let .pane(pane):
            return panes[pane.id]
        case let .branch(axis, children, _):
            let elements = children.enumerated().map { index, child in
                build(child, path: path + [index], panes: panes) ?? Border()
            }
            let branch = SplitBranch(axis: axis, children: elements)
            branch.onCommit = { [weak self] in self?.onResize(path, $0) }
            branches[path] = branch
            return branch.view
        }
    }

    private func size(_ node: SplitNode, path: [Int]) {
        guard case let .branch(_, children, fractions) = node else { return }
        branches[path]?.size(fractions.count == children.count
            ? fractions : Array(repeating: 1 / Double(children.count), count: children.count))
        for (index, child) in children.enumerated() { size(child, path: path + [index]) }
    }
}

@MainActor
private final class SplitBranch {
    private struct Drag {
        let boundary: Int
        let start: Double
        let fractions: [Double]
        var live: [Double]
    }

    let view = Grid()
    var onCommit: @MainActor ([Double]) -> Void = { _ in }
    private let axis: SplitAxis
    private var columns: [ColumnDefinition] = []
    private var rows: [RowDefinition] = []
    private var fractions: [Double] = []
    private var sliders: [DividerSlider] = []
    private var drag: Drag?

    init(axis: SplitAxis, children: [FrameworkElement]) {
        self.axis = axis
        for (index, child) in children.enumerated() {
            if index > 0 {
                addTrack(SidebarStyle.pixels(SplitPaneSizes.handle))
                place(handle(index - 1), at: 2 * index - 1)
            }
            addTrack(SidebarStyle.star)
            place(child, at: 2 * index)
        }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.followSizes() }
    }

    func clear() {
        view.children.clear()
    }

    func size(_ next: [Double]) {
        fractions = next
        if drag == nil { apply(next) }
        followSizes()
    }

    private func followSizes() {
        guard available > 0 else { return }
        for (index, slider) in sliders.enumerated() where fractions.indices.contains(index + 1) {
            slider.follow(fractions[index] * available, in: 0...(fractions[index] + fractions[index + 1]) * available)
        }
    }

    private var isHorizontal: Bool { axis == .horizontal }

    private var available: Double {
        (isHorizontal ? view.actualWidth : view.actualHeight) - Double(max(0, fractions.count - 1)) * SplitPaneSizes.handle
    }

    private func apply(_ shares: [Double]) {
        for (index, share) in shares.enumerated() {
            let length = GridLength(value: max(share, 0.0001), gridUnitType: .star)
            if isHorizontal, columns.indices.contains(2 * index) { columns[2 * index].width = length }
            if !isHorizontal, rows.indices.contains(2 * index) { rows[2 * index].height = length }
        }
    }

    private func addTrack(_ length: GridLength) {
        if isHorizontal {
            let column = ColumnDefinition()
            column.width = length
            columns.append(column)
            view.columnDefinitions.append(column)
        } else {
            let row = RowDefinition()
            row.height = length
            rows.append(row)
            view.rowDefinitions.append(row)
        }
    }

    private func place(_ element: FrameworkElement, at track: Int) {
        if isHorizontal { try? Grid.setColumn(element, Int32(track)) } else { try? Grid.setRow(element, Int32(track)) }
        view.children.append(element)
    }

    private func position(_ args: PointerRoutedEventArgs) -> Double? {
        guard let point = try? args.getCurrentPoint(view) else { return nil }
        return Double(isHorizontal ? point.position.x : point.position.y)
    }

    private func moved(_ from: [Double], boundary: Int, by delta: Double) -> [Double] {
        SplitPaneSizes.moving(from, boundary: boundary, by: delta, available: available, axis: axis)
    }

    private func handle(_ boundary: Int) -> FrameworkElement {
        let grip = Border(), line = Border()
        grip.background = SidebarStyle.clear
        line.background = WindowsTheme.separator.brush
        if isHorizontal {
            line.width = 1
            line.horizontalAlignment = .center
        } else {
            line.height = 1
            line.verticalAlignment = .center
        }
        line.isHitTestVisible = false
        let slider = DividerSlider(axis, name: L10n.string("Resize panes"), growsForward: true)
        slider.onMove = { [weak self] in
            guard let self, self.fractions.indices.contains(boundary + 1) else { return }
            let change = $0 / max(self.available, 1) - self.fractions[boundary]
            self.onCommit(self.moved(self.fractions, boundary: boundary, by: change))
        }
        slider.onFocus = {
            line.background = ($0 ? WindowsTheme.accent : WindowsTheme.separator).brush
        }
        sliders.append(slider)
        let parts = Grid()
        for part in [line, slider.view] as [FrameworkElement] { parts.children.append(part) }
        grip.child = parts
        grip.pointerEntered.addHandler { [weak self] _, _ in
            guard let self else { return }
            SidebarSplitter.showResizeCursor(self.axis)
        }
        grip.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let grip = sender as? UIElement,
                  let start = self.position(args) else { return }
            args.handled = true
            guard (try? grip.capturePointer(args.pointer)) == true else { return }
            self.drag = Drag(boundary: boundary, start: start, fractions: self.fractions, live: self.fractions)
        }
        grip.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            SidebarSplitter.showResizeCursor(self.axis)
            guard var drag = self.drag, drag.boundary == boundary, let position = self.position(args) else { return }
            drag.live = self.moved(drag.fractions, boundary: boundary, by: (position - drag.start) / max(self.available, 1))
            self.drag = drag
            self.apply(drag.live)
            args.handled = true
        }
        grip.pointerReleased.addHandler { [weak self] sender, args in
            guard let self, let args, self.drag?.boundary == boundary else { return }
            _ = try? (sender as? UIElement)?.releasePointerCapture(args.pointer)
            self.finish()
            args.handled = true
        }
        grip.pointerCaptureLost.addHandler { [weak self] _, _ in self?.finish() }
        grip.doubleTapped.addHandler { [weak self] _, args in
            guard let self, self.fractions.indices.contains(boundary + 1) else { return }
            args?.handled = true
            let even = (self.fractions[boundary] + self.fractions[boundary + 1]) / 2
            self.onCommit(self.moved(self.fractions, boundary: boundary, by: even - self.fractions[boundary]))
        }
        return grip
    }

    private func finish() {
        guard let drag else { return }
        self.drag = nil
        guard drag.live != drag.fractions else { return }
        onCommit(drag.live)
    }
}
