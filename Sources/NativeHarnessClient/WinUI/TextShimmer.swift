import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TextShimmer {
    private static let bandWidth: Float = 0.45
    private static let way: (from: Float, to: Float) = (-1, 1.2)
    private static let duration: Int64 = 20_000_000
    private static let settings = UWP.UISettings()

    private let words: TextBlock
    private var band: WinAppSDK.CompositionLinearGradientBrush?
    private var drawn: UWP.Color?
    private var isSweeping = false

    init(_ words: TextBlock) {
        self.words = words
    }

    func tick() {
        guard !isSweeping else {
            isSweeping = false
            return
        }
        guard Self.settings.animationsEnabled, WindowCover.shared.isAnyWatched, isOnScreen else { return }
        if band == nil || drawn != WindowsTheme.text.color { draw() }
        guard let band, let compositor = band.compositor else { return }
        isSweeping = true
        Self.move("StartPoint", of: band, by: 0, compositor)
        Self.move("EndPoint", of: band, by: Self.bandWidth, compositor)
    }

    private var isOnScreen: Bool {
        guard words.isLoaded, let root = words.xamlRoot, root.isHostVisible, let content = root.content,
              let frame = TaskDrag.frame(of: words, in: content),
              frame.intersects(CGRect(x: 0, y: 0, width: Double(root.size.width), height: Double(root.size.height)))
        else { return false }
        var above: DependencyObject? = words
        while let element = above {
            if (element as? UIElement)?.visibility == .collapsed { return false }
            above = try? VisualTreeHelper.getParent(element)
        }
        return true
    }

    private func draw() {
        guard let compositor = try? ElementCompositionPreview.getElementVisual(words)?.compositor,
              let sprite = try? compositor.createSpriteVisual(), let brush = try? compositor.createMaskBrush(),
              let band = try? compositor.createLinearGradientBrush(), let mask = try? words.getAlphaMask() else { return }
        let color = WindowsTheme.text.color, clear = UWP.Color(a: 0, r: color.r, g: color.g, b: color.b)
        for (place, color) in [(0, clear), (0.5, color), (1, clear)] as [(Float, UWP.Color)] {
            if let stop = try? compositor.createColorGradientStop(place, color) { band.colorStops?.append(stop) }
        }
        brush.mask = mask
        brush.source = band
        sprite.brush = brush
        sprite.relativeSizeAdjustment = Vector2(x: 1, y: 1)
        try? ElementCompositionPreview.setElementChildVisual(words, sprite)
        self.band = band
        drawn = color
    }

    private static func move(_ point: String, of band: WinAppSDK.CompositionLinearGradientBrush, by offset: Float,
                             _ compositor: WinAppSDK.Compositor) {
        guard let moving = try? compositor.createVector2KeyFrameAnimation(),
              let steady = try? compositor.createLinearEasingFunction() else { return }
        try? moving.insertKeyFrame(0, Vector2(x: way.from + offset, y: 0), steady)
        try? moving.insertKeyFrame(1, Vector2(x: way.to + offset, y: 0), steady)
        moving.duration = WindowsFoundation.TimeSpan(duration: duration)
        try? band.startAnimation(point, moving)
    }
}
