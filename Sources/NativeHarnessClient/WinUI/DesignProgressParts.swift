import Foundation
import UWP
import WinUI

@MainActor
enum DesignProgressParts {
    private typealias Progress = DesignProgressMetrics

    static func spinner(isLarge: Bool = false, color: ThemeColor = WindowsTheme.secondaryText,
                        track: ThemeColor? = DesignPartColors.edge) -> FrameworkElement {
        let line = Double(Progress.spinnerLine)
        let size = Double(isLarge ? Progress.largeSpinner : Progress.spinner) + line
        return WorkingRing.view(size: size, thickness: line, share: Double(Progress.arcShare), color: color, track: track)
    }

    static func working(_ isDesign: Bool, size: Double = 12, isLarge: Bool = false) -> FrameworkElement {
        isDesign ? spinner(isLarge: isLarge) : WorkingRing.view(size: size)
    }

    static func spinner(named name: String, isLarge: Bool = false) -> Grid {
        let whole = Grid(), spoken = unseen(name)
        whole.verticalAlignment = .center
        whole.children.append(spoken)
        whole.children.append(spinner(isLarge: isLarge))
        return whole
    }

    private static func unseen(_ words: String) -> TextBlock {
        let block = TextBlock()
        block.text = words
        block.fontSize = 1
        block.opacity = 0
        block.isHitTestVisible = false
        block.maxWidth = 1
        block.textWrapping = .noWrap
        return block
    }

    static func meter(_ value: Double, name: String, warns: Bool = false) -> Grid {
        let share = WindowsDesignShare.share(value), height = Double(Progress.meter)
        let spoken = TextBlock()
        spoken.text = L10n.format("%@, %@", name, WindowsDesignShare.percent(share))
        spoken.fontSize = 1
        spoken.opacity = 0
        spoken.isHitTestVisible = false
        let meter = Grid()
        meter.height = height
        meter.children.append(spoken)
        meter.children.append(RailMeter.element(share, tint: warns ? WindowsTheme.warn : WindowsTheme.accent, height: height,
                                                least: share > 0 ? height : 0))
        return meter
    }

    static func ring(_ value: Double, name: String) -> ProgressRing {
        let ring = ProgressRing()
        ring.isIndeterminate = false
        ring.minimum = 0
        ring.maximum = 100
        ring.minWidth = 0
        ring.minHeight = 0
        ring.width = Double(Progress.ring + Progress.ringLine)
        ring.height = Double(Progress.ring + Progress.ringLine)
        ring.background = DesignPartColors.edge.brush
        ring.verticalAlignment = .center
        try? AutomationProperties.setName(ring, name)
        show(value, in: ring)
        return ring
    }

    static func show(_ value: Double, in ring: ProgressRing) {
        ring.value = WindowsDesignShare.share(value) * 100
        ring.foreground = (WindowsDesignShare.warns(used: value) ? WindowsTheme.warn : WindowsTheme.accent).brush
    }
}
