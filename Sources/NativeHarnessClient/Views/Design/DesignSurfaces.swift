import SwiftUI

struct DesignPlate: ViewModifier {
    var radius: CGFloat = ParityRadius.row
    var isLifted = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isDark = colorScheme == .dark, isStrong = contrast == .increased
        content.background {
            shape.fill(isLifted ? ParityTheme.lifted : ParityTheme.raised)
                .shadow(color: .black.opacity(isDark ? 0 : DesignPlateMetrics.shadowOpacity), radius: DesignPlateMetrics.shadowRadius,
                        y: DesignPlateMetrics.shadowY)
                .overlay {
                    shape.strokeBorder(isDark ? ParityTheme.separator
                                       : .black.opacity(isStrong ? 0.4 : DesignPlateMetrics.borderOpacity),
                                       lineWidth: isStrong ? 1 : DesignPlateMetrics.border)
                }
        }
    }
}

extension View {
    func designPlate(_ radius: CGFloat = ParityRadius.row, isLifted: Bool = false) -> some View {
        modifier(DesignPlate(radius: radius, isLifted: isLifted))
    }

    func designFocusRing<S: InsettableShape>(in shape: S) -> some View {
        modifier(DesignFocusRing(shape: shape))
    }

    func designFocusRing<S: InsettableShape>(in shape: S, isFocused: Bool) -> some View {
        modifier(DesignFocusGate(shape: shape, isFocused: isFocused))
    }
}

private struct DesignFocusRing<S: InsettableShape>: ViewModifier {
    let shape: S
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content.focused($isFocused).designFocusRing(in: shape, isFocused: isFocused)
    }
}

private struct DesignFocusGate<S: InsettableShape>: ViewModifier {
    let shape: S
    let isFocused: Bool
    @State private var cameByKeyboard = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    func body(content: Content) -> some View {
        content.focusEffectDisabled()
            .overlay { if isFocused, cameByKeyboard || voiceOver { DesignFocusOutline(shape: shape) } }
            .onChange(of: isFocused, initial: true) { _, focused in
                cameByKeyboard = focused && ParityInteraction.currentEventIsKeyboard
            }
    }
}

private struct DesignFocusOutline<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        shape.inset(by: -DesignFocusRingMetrics.outset)
            .strokeBorder(ParityTheme.text.opacity(contrast == .increased ? DesignFocusRingMetrics.strongOpacity
                                                   : DesignFocusRingMetrics.opacity),
                          lineWidth: DesignFocusRingMetrics.width)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct DesignCard<Content: View>: View {
    var padding: CGFloat = ParitySpace.s16
    @ViewBuilder let content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ParityTheme.card, in: shape)
            .overlay { if contrast == .increased { shape.strokeBorder(ParityTheme.separator, lineWidth: 1) } }
    }
}

struct DesignRule: View {
    var isVertical = false

    var body: some View {
        ParityTheme.separator
            .frame(width: isVertical ? 1 : nil, height: isVertical ? nil : 1)
            .accessibilityHidden(true)
    }
}
