import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class CardShadow {
    let view = Grid()
    var isRaised = false {
        didSet { if isRaised != oldValue { draw() } }
    }

    private struct Layer {
        let sprite: WinAppSDK.SpriteVisual
        let shadow: WinAppSDK.DropShadow
    }

    private static let edgeBlur: Float = 3
    private static let restingBlur: Float = 22
    private static let raisedBlur: Float = 28
    private let outline = WinUI.Rectangle()
    private var layers: (edge: Layer, soft: Layer)?

    init(cornerRadius: Double, fill: ThemeColor) {
        view.isHitTestVisible = false
        outline.radiusX = cornerRadius
        outline.radiusY = cornerRadius
        outline.fill = fill.brush
        view.children.append(outline)
        view.loaded.addHandler { [weak self] _, _ in self?.make() }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        view.actualThemeChanged.addHandler { [weak self] _, _ in self?.draw() }
    }

    private func make() {
        guard layers == nil, let compositor = try? ElementCompositionPreview.getElementVisual(view)?.compositor,
              let holder = try? compositor.createContainerVisual(), let mask = try? outline.getAlphaMask(),
              let edge = Self.layer(compositor, mask: mask), let soft = Self.layer(compositor, mask: mask) else { return }
        try? holder.children.insertAtTop(soft.sprite)
        try? holder.children.insertAtTop(edge.sprite)
        layers = (edge, soft)
        draw()
        fit()
        try? ElementCompositionPreview.setElementChildVisual(view, holder)
    }

    private static func layer(_ compositor: WinAppSDK.Compositor, mask: WinAppSDK.CompositionBrush) -> Layer? {
        guard let sprite = try? compositor.createSpriteVisual(), let shadow = try? compositor.createDropShadow() else { return nil }
        shadow.mask = mask
        sprite.shadow = shadow
        return Layer(sprite: sprite, shadow: shadow)
    }

    private func fit() {
        guard let layers else { return }
        let size = Vector2(x: Float(view.actualWidth), y: Float(view.actualHeight))
        layers.edge.sprite.size = size
        layers.soft.sprite.size = size
    }

    private func draw() {
        guard let layers else { return }
        let isDark = view.actualTheme == .dark
        layers.edge.shadow.color = Self.black(isDark ? 0.28 : 0.045)
        layers.edge.shadow.blurRadius = Self.edgeBlur
        layers.edge.shadow.offset = Vector3(x: 0, y: 1, z: 0)
        layers.soft.shadow.color = Self.black(isDark ? (isRaised ? 0.42 : 0.30) : (isRaised ? 0.095 : 0.065))
        layers.soft.shadow.blurRadius = isRaised ? Self.raisedBlur : Self.restingBlur
        layers.soft.shadow.offset = Vector3(x: 0, y: isRaised ? 5 : 4, z: 0)
    }

    private static func black(_ alpha: Double) -> UWP.Color {
        UWP.Color(a: UInt8((alpha * 255).rounded()), r: 0, g: 0, b: 0)
    }
}
