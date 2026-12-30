import SwiftUI

struct BotFacePickPane: View {
    @Binding var look: BotCreatureLook
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DesignSegments(label: L10n.string("Style"), options: BotCreatureStyle.allCases, selection: $look.style) { $0.title }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 6) {
                ForEach(BotCreature.allCases, id: \.self) { creature in
                    BotFacePickCell(isOn: creature == look.creature, side: 54 * interfaceScale) {
                        BotFaceView(source: .creature(BotCreatureLook(style: look.style, creature: creature, tint: look.tint)),
                                    size: 42 * interfaceScale)
                    } action: {
                        look.creature = creature
                    }
                    .help(creature.title)
                    .accessibilityLabel(creature.title)
                }
            }
            HStack(spacing: 0) {
                ForEach(BotCreatureTint.allCases, id: \.self) { tint in
                    BotFacePickCell(isOn: tint == look.tint, side: 32 * interfaceScale) {
                        Circle().fill(swatch(tint)).frame(width: 18 * interfaceScale, height: 18 * interfaceScale)
                    } action: {
                        look.tint = tint
                    }
                    .help(tint.title)
                    .accessibilityLabel(tint.title)
                    if tint != BotCreatureTint.allCases.last { Spacer(minLength: 0) }
                }
            }
        }
    }

    private func swatch(_ tint: BotCreatureTint) -> Color {
        if let target = tint.target {
            return Color(.sRGB, red: Double(target >> 16 & 255) / 255, green: Double(target >> 8 & 255) / 255,
                         blue: Double(target & 255) / 255)
        }
        let natural = BotCreatureShelf.shared.naturalSwatch(look)
        return Color(.sRGB, red: natural[0], green: natural[1], blue: natural[2])
    }
}

struct BotFacePickCell<Content: View>: View {
    let isOn: Bool
    let side: CGFloat
    @ViewBuilder let content: () -> Content
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            content()
                .frame(width: side, height: side)
                .background {
                    if isOn { RoundedRectangle(cornerRadius: side * 0.28, style: .continuous).fill(ParityTheme.selectedFill) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
