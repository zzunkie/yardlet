import Foundation
import UWP
import WinUI

struct DeskAxisWords: Equatable {
    var showsTime: Bool
    var isLow: Bool
    var lines: Int32

    init(height: Double, scale: Double) {
        showsTime = height >= 30 * scale
        isLow = height < 22 * scale
        lines = height >= 34 * scale ? 2 : 1
    }
}

@MainActor
final class DeskAxisView {
    private struct Scale: Equatable {
        var perHour: Double
        var firstHour: Int
    }

    let view = Border()
    var onChoose: @MainActor (DeskReading.Axis.Choice) -> Void = { _ in }

    private let scroller = ScrollViewer()
    private let canvas = Grid()
    private let hours = Grid()
    private let items = Grid()
    private let nowLine = Grid()
    private var hourParts: [(hour: Int, line: Border, words: TextBlock)] = []
    private var blocks: [String: CalendarBlock] = [:]
    private var shown: DeskReading.Axis?
    private var opening: Int?
    private var topHour: Int?
    private var scale: Scale?
    private var pendingScrolls = 0

    init() {
        view.background = WindowsTheme.elevated.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ComposerParts.corners(WindowsTheme.panelCornerRadius)
        view.padding = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        scroller.verticalScrollBarVisibility = .hidden
        scroller.horizontalScrollBarVisibility = .disabled
        canvas.verticalAlignment = .top
        items.tabFocusNavigation = .local
        view.xyFocusKeyboardNavigation = .enabled
        makeNowLine()
        for part in [hours, items, nowLine] { canvas.children.append(part) }
        scroller.content = canvas
        view.child = scroller
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.noteTopHour() }
    }

    func reset() {
        opening = nil
        topHour = nil
        scale = nil
    }

    func show(_ axis: DeskReading.Axis?) {
        guard axis != shown else { return }
        shown = axis
        makeBlocks(axis?.blocks ?? [])
        guard let axis else { return reset() }
        makeHours(axis.layout.hours)
        try? AutomationProperties.setName(scroller, L10n.format("Time axis now %@", DeskDay.spoken(axis.now)))
        place()
    }

    private func makeNowLine() {
        nowLine.height = 7
        nowLine.verticalAlignment = .top
        nowLine.isHitTestVisible = false
        let line = Border()
        line.height = 1.5
        line.verticalAlignment = .center
        line.margin = Thickness(left: 7, top: 0, right: 0, bottom: 0)
        line.background = CalendarParts.nowLine.brush
        let dot = Ellipse()
        dot.width = 7
        dot.height = 7
        dot.horizontalAlignment = .left
        dot.fill = CalendarParts.nowLine.brush
        nowLine.children.append(line)
        nowLine.children.append(dot)
        try? AutomationProperties.setAccessibilityView(nowLine, .raw)
    }

    private func makeHours(_ range: ClosedRange<Int>) {
        guard hourParts.map(\.hour) != Array(range) else { return }
        hours.children.clear()
        hourParts = range.map { hour in
            let line = Border()
            line.height = 1
            line.verticalAlignment = .top
            line.background = WindowsTheme.separator.brush
            line.isHitTestVisible = false
            hours.children.append(line)
            let words = ConversationStyle.steady(ComposerParts.label(
                hour < range.upperBound ? String(format: "%02d:00", hour) : "", size: 11, weight: 400))
            words.horizontalAlignment = .left
            words.verticalAlignment = .top
            try? AutomationProperties.setAccessibilityView(words, .raw)
            hours.children.append(words)
            return (hour, line, words)
        }
    }

    private func makeBlocks(_ next: [DeskReading.Axis.Block]) {
        var kept = blocks
        blocks = [:]
        for (index, item) in next.enumerated() where blocks[item.item.id] == nil {
            let old = kept.removeValue(forKey: item.item.id)
            let block = old ?? CalendarBlock(kind: item.state.kind)
            let choice = item.choice
            block.onChoose = { [weak self] in self?.onChoose(choice) }
            block.view.tabIndex = Int32(index)
            if old == nil {
                block.view.horizontalAlignment = .left
                block.view.verticalAlignment = .top
                items.children.append(block.view)
            }
            blocks[item.item.id] = block
        }
        for old in kept.values {
            var index: UInt32 = 0
            if items.children.indexOf(old.view, &index) { items.children.removeAt(index) }
        }
    }

    func place() {
        guard let shown, scroller.actualHeight > 0, scroller.actualWidth > 0 else { return }
        let ratio = TextScale.shared.value.ratio(12), column = scroller.actualHeight, width = scroller.actualWidth
        var layout = shown.layout
        layout.scale = CGFloat(ratio)
        let opening = opening ?? layout.opening(at: shown.now)
        let rest = layout.hours.upperBound - opening
        let perHour = Double(DeskAxisLayout.hourHeight(column: CGFloat(column), rest: rest, scale: layout.scale))
        let below = max(Double(layout.inset), column - Double(rest) * perHour)
        canvas.height = perHour * Double(layout.hours.count - 1) + below
        for part in hourParts {
            let top = Double(layout.line(at: part.hour, hourHeight: CGFloat(perHour)))
            part.line.margin = Thickness(left: Double(layout.labelWidth), top: top, right: 0, bottom: 0)
            part.words.margin = Thickness(left: 0, top: top - 7 * ratio, right: 0, bottom: 0)
        }
        for item in shown.blocks {
            guard let block = blocks[item.item.id] else { continue }
            let frame = layout.frame(of: item.item, width: CGFloat(width), hourHeight: CGFloat(perHour))
            let words = DeskAxisWords(height: Double(frame.height), scale: ratio)
            var state = item.state
            if !words.showsTime { state.time = nil }
            state.isLow = words.isLow
            state.lines = words.lines
            block.show(state)
            block.view.width = Double(frame.width)
            block.view.height = Double(frame.height)
            block.view.margin = Thickness(left: Double(frame.minX), top: Double(frame.minY), right: 0, bottom: 0)
        }
        let now = Double(layout.offset(of: shown.now, hourHeight: CGFloat(perHour)))
        nowLine.margin = Thickness(left: Double(layout.labelWidth) - 5, top: now - 3.5, right: 0, bottom: 0)
        nowLine.visibility = layout.day.contains(shown.now) ? .visible : .collapsed
        let next = Scale(perHour: perHour, firstHour: layout.hours.lowerBound)
        guard next != scale else { return }
        self.opening = opening
        scale = next
        scroll(to: topHour ?? opening)
    }

    private func scroll(to hour: Int) {
        topHour = hour
        pendingScrolls += 1
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pendingScrolls -= 1
            guard self.pendingScrolls == 0, let scale = self.scale else { return }
            try? self.scroller.updateLayout()
            _ = try? self.scroller.changeView(nil, Double(hour - scale.firstHour) * scale.perHour, nil, true)
        }
    }

    private func noteTopHour() {
        guard pendingScrolls == 0, let scale else { return }
        topHour = scale.firstHour + Int((scroller.verticalOffset / scale.perHour).rounded())
    }
}
