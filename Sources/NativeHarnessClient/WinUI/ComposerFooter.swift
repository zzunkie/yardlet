import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ComposerFooter {
    struct Rows: Equatable {
        var chips: [Range<Int>]
        var actionsShareLast: Bool
    }

    let view = Grid()
    let leading = StackPanel()
    let trailing = StackPanel()
    private var isWrapped = false
    nonisolated static let spacing: Double = 7
    private static let rowSpacing: Double = 4
    private static let shortestTitle: Double = 36

    init() {
        view.margin = Thickness(left: 10, top: 0, right: 9, bottom: 9)
        view.columnSpacing = Self.spacing
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto])
        for _ in 0..<2 {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            view.rowDefinitions.append(row)
        }
        for group in [leading, trailing] {
            group.orientation = .horizontal
            group.spacing = Self.spacing
            group.verticalAlignment = .center
            view.children.append(group)
        }
        trailing.horizontalAlignment = .right
        place(nil)
    }

    nonisolated static func rows(of chips: [Double], actions: Double, in width: Double) -> Rows {
        var rows: [Range<Int>] = []
        var start = 0, used = 0.0
        for (index, chip) in chips.enumerated() {
            let count = index - start
            var needed = chip
            if index == chips.count - 1, count != 1, chip + spacing + actions <= width { needed += spacing + actions }
            if count > 0, used + spacing + needed > width {
                rows.append(start..<index)
                start = index
                used = 0
            }
            used += (index > start ? spacing : 0) + chip
        }
        if !chips.isEmpty { rows.append(start..<chips.count) }
        return Rows(chips: rows, actionsShareLast: chips.isEmpty || used + spacing + actions <= width)
    }

    nonisolated static func shortensModel(actions: Double, room: Double) -> Bool { room >= actions / 2 }

    func fit(width: Double, model: ComposerParts.ControlLabel?) {
        guard width > 0 else { return }
        unwrap()
        Self.showWhole(model)
        let actions = Self.width(of: trailing)
        let room = width - Self.width(of: leading) - Self.spacing
        if actions <= room || Self.shortensModel(actions: actions, room: room) && shorten(model, to: room) { return place(nil) }
        Self.showWhole(model)
        if actions > width { shorten(model, to: width, atLeast: 0) }
        wrap(in: width)
    }

    private static func showWhole(_ model: ComposerParts.ControlLabel?) {
        guard let model else { return }
        model.title.maxWidth = model.titleLimit
        model.detail.visibility = model.hasDetail ? .visible : .collapsed
    }

    @discardableResult
    private func shorten(_ model: ComposerParts.ControlLabel?, to room: Double,
                         atLeast shortest: Double = ComposerFooter.shortestTitle) -> Bool {
        guard let model else { return false }
        model.detail.visibility = .collapsed
        let overflow = Self.width(of: trailing) - room
        guard overflow > 0 else { return true }
        let title = max(0, Self.width(of: model.title) - overflow).rounded(.down)
        guard title >= shortest else { return false }
        model.title.maxWidth = title
        return true
    }

    private var chips: [FrameworkElement] {
        (0..<leading.children.size).compactMap { leading.children.getAt($0) as? FrameworkElement }
    }

    private func unwrap() {
        guard isWrapped else { return }
        isWrapped = false
        leading.height = .nan
        for chip in chips { chip.translation = WindowsFoundation.Vector3(x: 0, y: 0, z: 0) }
    }

    private func wrap(in width: Double) {
        let chips = chips.filter { $0.visibility == .visible }, widths = chips.map(Self.width)
        let actions = min(Self.width(of: trailing), width)
        let rows = Self.rows(of: widths, actions: actions, in: width)
        let heights = rows.chips.enumerated().map { index, row in
            let shares = rows.actionsShareLast && index == rows.chips.count - 1
            return row.reduce(shares ? ComposerParts.buttonSize : 0) { max($0, Double(chips[$1].desiredSize.height)) }
        }
        let height = heights.reduce(0, +) + Self.rowSpacing * Double(max(0, heights.count - 1))
        isWrapped = true
        leading.height = height
        var top = 0.0, left = 0.0
        for (row, rowHeight) in zip(rows.chips, heights) {
            let start = left
            for index in row {
                let y = top + (rowHeight - height) / 2
                chips[index].translation = WindowsFoundation.Vector3(x: Float(-start), y: Float(y), z: 0)
                left += widths[index] + Self.spacing
            }
            top += rowHeight + Self.rowSpacing
        }
        place(rows)
    }

    private func place(_ rows: Rows?) {
        let isBelow = rows?.actionsShareLast == false
        try? Grid.setColumnSpan(leading, rows == nil ? 1 : 2)
        try? Grid.setRow(trailing, isBelow ? 1 : 0)
        try? Grid.setColumn(trailing, rows == nil ? 1 : 0)
        try? Grid.setColumnSpan(trailing, rows == nil ? 1 : 2)
        trailing.verticalAlignment = rows == nil || isBelow ? .center : .bottom
        trailing.margin = Thickness(left: 0, top: isBelow ? Self.rowSpacing : 0, right: 0, bottom: 0)
    }

    private static func width(of element: UIElement) -> Double {
        try? element.measure(.init(width: .infinity, height: .infinity))
        return Double(element.desiredSize.width)
    }
}
