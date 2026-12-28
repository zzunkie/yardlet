import SwiftUI

struct DesignComposerSurface: ViewModifier {
    let isFocused: Bool
    let accentBorder: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.composer, style: .continuous)
        content
            .designFloating(in: shape)
            .overlay {
                if accentBorder || isFocused {
                    shape.strokeBorder(accentBorder ? ParityTheme.accent : ParityTheme.text.opacity(contrast == .increased ? 0.7 : 0.22),
                                       lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}
