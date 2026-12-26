import Foundation
import UWP
import WinUI

@MainActor
enum LimitBar {
    private static let size: Double = 12
    private static let height: Double = 16
    private static let cells = 4...48
    private static let widestLine: Double = 600
    private static var knownCellWidth: Double?

    static func make(_ fraction: Double, tint: ThemeColor) -> Grid {
        let share = min(max(fraction, 0), 1)
        let filled = Border(), rest = part(WindowsTheme.text)
        filled.background = tint.brush
        let line = StackPanel()
        line.orientation = .horizontal
        line.children.append(filled)
        line.children.append(rest)
        line.horizontalAlignment = .left
        line.margin = Thickness(left: 0, top: 0, right: -widestLine, bottom: 0)
        let bar = Grid()
        bar.height = height
        bar.children.append(line)
        var drawn = 0
        bar.sizeChanged.addHandler { _, args in
            guard let width = args?.newSize.width, width.isFinite, width > 0 else { return }
            let count = min(max(Int(Double(width) / cellWidth), cells.lowerBound), cells.upperBound)
            guard count != drawn else { return }
            drawn = count
            let words = blocks(share, cells: count)
            filled.width = Double(words.filled.count) * cellWidth
            rest.text = words.rest
        }
        try? AutomationProperties.setAccessibilityView(bar, .raw)
        return bar
    }

    nonisolated static func blocks(_ fraction: Double, cells: Int) -> (filled: String, rest: String) {
        let filled = min(max(Int((fraction * Double(cells)).rounded()), 0), cells)
        return (String(repeating: "█", count: filled), String(repeating: "░", count: cells - filled))
    }

    private static func part(_ color: ThemeColor) -> TextBlock {
        let block = TextBlock()
        block.fontFamily = FontFamily(WindowsCodeFont.standardFamilies)
        block.fontSize = size
        block.isTextScaleFactorEnabled = false
        block.lineHeight = height
        block.lineStackingStrategy = .blockLineHeight
        block.foreground = color.brush
        block.textWrapping = .noWrap
        try? AutomationProperties.setAccessibilityView(block, .raw)
        return block
    }

    private static var cellWidth: Double {
        if let knownCellWidth { return knownCellWidth }
        let block = part(WindowsTheme.text)
        block.text = String(repeating: "█", count: 40)
        try? block.measure(.init(width: .infinity, height: .infinity))
        let width = Double(block.desiredSize.width) / 40
        guard width > 2 else { return size * 0.6 }
        knownCellWidth = width
        return width
    }
}
