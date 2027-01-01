import SwiftUI

enum DesignGlass {
    static func isDrawn(reduceTransparency: Bool) -> Bool {
        if #available(macOS 26.0, *) { return !reduceTransparency }
        return false
    }
}

struct DesignFloatingSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var isControl = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let isGlass = DesignGlass.isDrawn(reduceTransparency: reduceTransparency)
        content
            .environment(\.yardletOnGlass, isGlass)
            .background { if !isGlass { DesignSolidSurface(shape: shape, isControl: isControl) } }
            .modifier(DesignGlassLayer(shape: shape, isGlass: isGlass, isInteractive: isControl))
    }
}

private struct DesignGlassLayer<S: Shape>: ViewModifier {
    let shape: S
    let isGlass: Bool
    var isInteractive = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(isGlass ? .regular.interactive(isInteractive) : .identity, in: shape)
        } else {
            content
        }
    }
}

struct DesignSolidSurface<S: InsettableShape>: View {
    let shape: S
    var isControl = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        shape.fill(ParityTheme.raised)
            .shadow(color: .black.opacity(colorScheme == .dark ? DesignFloatingSurfaceMetrics.darkShadowOpacity
                                           : DesignFloatingSurfaceMetrics.shadowOpacity),
                    radius: isControl ? DesignFloatingSurfaceMetrics.controlShadowRadius : DesignFloatingSurfaceMetrics.shadowRadius,
                    y: isControl ? DesignFloatingSurfaceMetrics.controlShadowY : DesignFloatingSurfaceMetrics.shadowY)
            .overlay { shape.strokeBorder(ParityTheme.strongSeparator, lineWidth: DesignFloatingSurfaceMetrics.border) }
    }
}

struct DesignFloatingPlate: ViewModifier {
    var radius: CGFloat = DesignMetrics.floatingRadius
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isGlass = DesignGlass.isDrawn(reduceTransparency: reduceTransparency)
        let isDark = colorScheme == .dark
        content
            .foregroundStyle(ParityTheme.text)
            .environment(\.yardletOnGlass, isGlass)
            .clipShape(shape)
            .modifier(DesignGlassLayer(shape: shape, isGlass: isGlass))
            .overlay {
                shape.strokeBorder(isDark ? ParityTheme.strongSeparator
                                   : .black.opacity(contrast == .increased ? 0.5 : DesignFloatingPlateMetrics.borderOpacity),
                                   lineWidth: DesignFloatingPlateMetrics.border)
                    .allowsHitTesting(false)
            }
            .background {
                shape.fill(isGlass ? ParityTheme.canvas : ParityTheme.raised)
                    .shadow(color: .black.opacity(isDark ? DesignFloatingPlateMetrics.darkShadowOpacity
                                                   : DesignFloatingPlateMetrics.shadowOpacity),
                            radius: DesignFloatingPlateMetrics.shadowRadius, y: DesignFloatingPlateMetrics.shadowY)
            }
    }
}

extension View {
    func designSidePlate() -> some View {
        modifier(DesignFloatingPlate(radius: DesignMetrics.sidebarRadius))
    }

    func designFloatingPlate(_ radius: CGFloat = DesignMetrics.floatingRadius) -> some View {
        modifier(DesignFloatingPlate(radius: radius))
    }

    func designFloating(_ radius: CGFloat = ParityRadius.composer) -> some View {
        designFloating(in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    func designFloating<S: InsettableShape>(in shape: S, isControl: Bool = false) -> some View {
        modifier(DesignFloatingSurface(shape: shape, isControl: isControl))
    }
}
