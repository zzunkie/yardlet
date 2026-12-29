import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
struct HeldSpot {
    let element: FrameworkElement
    let height: Double
    let into: Double

    var isThere: Bool { element.isLoaded && element.actualHeight > 0 }

    var rewrapped: Double {
        let now = element.actualHeight
        return into < height ? into * now / height : now + into - height
    }
}

@MainActor
final class HeldPage {
    let hold: PageHold<[HeldSpot]>
    private let scroller: ScrollViewer
    private let content: FrameworkElement
    private let onScroll: @MainActor (_ byReader: Bool, _ isMoving: Bool) -> Void
    private var width: Double = 0
    private var lastPress: ContinuousClock.Instant?
    private static let below = 24.0
    private static let deepest = 16
    private static let mostCells: Int32 = 60

    init(_ scroller: ScrollViewer, holding content: FrameworkElement, followsEnd: Bool = false,
         onScroll: @escaping @MainActor (_ byReader: Bool, _ isMoving: Bool) -> Void = { _, _ in }) {
        self.scroller = scroller
        self.content = content
        self.onScroll = onScroll
        hold = PageHold(scroller, followsEnd: followsEnd)
        hold.lineInView = { [weak self] in self?.spots }
        hold.offset = { [weak self] in self?.offset(of: $0) }
        hold.isDrawn = { $0.last?.isThere == true }
        content.sizeChanged.addHandler { [weak self] _, _ in self?.resized() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.resized() }
        scroller.viewChanged.addHandler { [weak self] _, args in
            guard let self else { return }
            let isMoving = args?.isIntermediate == true
            self.onScroll(self.hold.scrolled(isMoving: isMoving), isMoving)
        }
        content.tapped.addHandler { [weak self] _, _ in self?.lastPress = .now }
        content.previewKeyUp.addHandler { [weak self] _, args in
            if args?.key == .enter || args?.key == .space { self?.lastPress = .now }
        }
    }

    private var wasJustPressed: Bool { lastPress.map { $0.duration(to: .now) < .milliseconds(300) } ?? false }

    private func resized() {
        let isWrappedAnew = content.actualWidth != width
        width = content.actualWidth
        hold.notice()
        if !isWrappedAnew, wasJustPressed { hold.readerStands() } else { hold.keep() }
        if hold.isResting { hold.scrollToEnd() }
        hold.lookSoon()
    }

    private func top(of element: FrameworkElement) -> Double? {
        (try? element.transformToVisual(content)?.transformPoint(Point(x: 0, y: 0)).y).map(Double.init)
    }

    private var spots: [HeldSpot]? {
        let line = scroller.verticalOffset + Self.below
        var spots: [HeldSpot] = [], element = content
        while spots.count < Self.deepest, let next = part(of: element, above: line) {
            spots.append(HeldSpot(element: next.element, height: next.element.actualHeight, into: line - next.top))
            element = next.element
        }
        return spots.isEmpty ? nil : spots
    }

    private func part(of element: FrameworkElement, above line: Double) -> (element: FrameworkElement, top: Double)? {
        guard !(element is TextBlock), let count = try? VisualTreeHelper.getChildrenCount(element), count > 0 else { return nil }
        func child(_ index: Int32) -> (element: FrameworkElement, top: Double)? {
            guard let child = (try? VisualTreeHelper.getChild(element, index)) as? FrameworkElement, child.actualHeight > 0,
                  let top = top(of: child) else { return nil }
            return (child, top)
        }
        if let stack = element as? StackPanel, stack.orientation == .vertical {
            var low: Int32 = 0, high = count
            while low < high {
                let middle = (low + high) / 2
                var shown = middle, part = child(middle)
                while part == nil, shown > low {
                    shown -= 1
                    part = child(shown)
                }
                if let part, part.top > line { high = shown } else { low = middle + 1 }
            }
            for index in (0..<low).reversed() {
                if let part = child(index) { return part.top <= line ? part : nil }
            }
            return nil
        }
        guard count <= Self.mostCells else { return nil }
        return (0..<count).compactMap(child).filter { $0.top <= line }.max { $0.top < $1.top }
    }

    private func offset(of spots: [HeldSpot]) -> Double? {
        for (depth, spot) in spots.enumerated().reversed() where spot.isThere {
            guard let top = top(of: spot.element) else { continue }
            let into = depth == spots.count - 1 ? spot.rewrapped : min(spot.into, spot.element.actualHeight)
            return top + into - Self.below
        }
        return nil
    }
}
