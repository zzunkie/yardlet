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
        let surface = content
            .environment(\.yardletOnGlass, isGlass)
            .background { if !isGlass { DesignSolidSurface(shape: shape, isControl: isControl) } }
        if #available(macOS 26.0, *) {
            surface.glassEffect(isGlass ? .regular.interactive(isControl) : .identity, in: shape)
        } else {
            surface
        }
    }
}

struct DesignSolidSurface<S: InsettableShape>: View {
    let shape: S
    var isControl = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        shape.fill(ParityTheme.raised)
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.12), radius: isControl ? 3 : 14, y: isControl ? 1 : 5)
            .overlay { shape.strokeBorder(ParityTheme.strongSeparator, lineWidth: 1) }
    }
}

extension View {
    func designFloating(_ radius: CGFloat = ParityRadius.composer) -> some View {
        designFloating(in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    func designFloating<S: InsettableShape>(in shape: S, isControl: Bool = false) -> some View {
        modifier(DesignFloatingSurface(shape: shape, isControl: isControl))
    }
}
