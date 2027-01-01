import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class CardShadow {
    let view = Grid()
    var look: Look {
        didSet { if look != oldValue { draw() } }
    }

    var isRaised: Bool {
        get { look == .raised }
        set { look = newValue ? .raised : .resting }
    }

    struct Look: Equatable {
        struct Layer: Equatable {
            var light: Double, dark: Double, blur: Float, drop: Float

            static let none = Layer(light: 0, dark: 0, blur: 0, drop: 0)
        }

        var edge = Layer(light: 0.045, dark: 0.28, blur: 3, drop: 1)
        var soft = Layer(light: 0.065, dark: 0.30, blur: 22, drop: 4)

        static let resting = Look()
        static let raised = Look(soft: Layer(light: 0.095, dark: 0.42, blur: 28, drop: 5))
        static let floating = Look(edge: Layer(light: 0.06, dark: 0.30, blur: 4, drop: 1),
                                   soft: Layer(light: 0.14, dark: 0.45, blur: 36, drop: 8))
        static let request = Look(edge: .none, soft: Layer(light: 0.06, dark: 0.28, blur: 24, drop: 4))
        static let menu = Look(edge: .none, soft: Layer(light: 0.14, dark: 0.14, blur: 20, drop: 4))
        static let dialog = Look(edge: .none, soft: Layer(light: 0.18, dark: 0.18, blur: 24, drop: 4))
        static let pill = Look(edge: Layer(light: 0.06, dark: 0.30, blur: 4, drop: 1),
                               soft: Layer(light: 0.14, dark: 0.45, blur: 28, drop: 6))

        static func single(light: Double, dark: Double, radius: Double, drop: Double) -> Look {
            Look(edge: .none, soft: Layer(light: light, dark: dark, blur: Float(2 * radius), drop: Float(drop)))
        }

        static func composer(isInFront: Bool) -> Look {
            typealias Surface = DesignFloatingSurfaceMetrics
            return Look(edge: isInFront ? Layer(light: 0.05, dark: 0.05, blur: 20, drop: 3) : .none,
                        soft: Layer(light: Surface.shadowOpacity, dark: Surface.darkShadowOpacity,
                                    blur: Float(2 * Surface.shadowRadius), drop: Float(Surface.shadowY)))
        }
    }

    private struct Layer {
        let sprite: WinAppSDK.SpriteVisual
        let shadow: WinAppSDK.DropShadow
    }

    private let outline = WinUI.Rectangle()
    private var layers: (edge: Layer?, soft: Layer)?
    private let isSingle: Bool

    init(cornerRadius: Double, fill: ThemeColor, look: Look = .resting, isSingle: Bool = false) {
        self.look = look
        self.isSingle = isSingle
        view.isHitTestVisible = false
        outline.radiusX = cornerRadius
        outline.radiusY = cornerRadius
        outline.fill = fill.brush
        view.children.append(outline)
        view.loaded.addHandler { [weak self] _, _ in self?.make() }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        view.actualThemeChanged.addHandler { [weak self] _, _ in self?.draw() }
    }

    func round(_ cornerRadius: Double) {
        guard outline.radiusX != cornerRadius else { return }
        outline.radiusX = cornerRadius
        outline.radiusY = cornerRadius
    }

    private func make() {
        guard layers == nil, let compositor = try? ElementCompositionPreview.getElementVisual(view)?.compositor,
              let holder = try? compositor.createContainerVisual(), let mask = try? outline.getAlphaMask(),
              let soft = Self.layer(compositor, mask: mask) else { return }
        let edge = isSingle ? nil : Self.layer(compositor, mask: mask)
        guard isSingle || edge != nil else { return }
        try? holder.children.insertAtTop(soft.sprite)
        if let edge { try? holder.children.insertAtTop(edge.sprite) }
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
        layers.edge?.sprite.size = size
        layers.soft.sprite.size = size
    }

    private func draw() {
        guard let layers else { return }
        let isDark = view.actualTheme == .dark
        for (shadow, layer) in [(layers.edge?.shadow, look.edge), (layers.soft.shadow, look.soft)] {
            guard let shadow else { continue }
            shadow.color = Self.black(isDark ? layer.dark : layer.light)
            shadow.blurRadius = layer.blur
            shadow.offset = Vector3(x: 0, y: layer.drop, z: 0)
        }
    }

    private static func black(_ alpha: Double) -> UWP.Color {
        UWP.Color(a: UInt8((alpha * 255).rounded()), r: 0, g: 0, b: 0)
    }
}
