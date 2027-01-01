import SwiftUI

struct SettingsThemeSwatches: View {
    let model: AppearanceThemeDraft
    @Environment(\.colorScheme) private var scheme

    private let columns = [GridItem(.adaptive(minimum: DesignSettingsMetrics.swatchMinimumWidth,
                                              maximum: DesignSettingsMetrics.swatchMaximumWidth),
                                    spacing: ParitySpace.s12, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.string("Color themes"))
                .font(.parity(.control, weight: .semibold, scale: 1))
                .foregroundStyle(ParityTheme.text)
                .padding(.leading, 2)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, alignment: .leading, spacing: ParitySpace.s12) {
                ForEach(YardletAccentPreference.allCases) { preset in
                    SettingsThemeSwatch(preset: preset, palette: Self.palette(for: preset, in: ThemeMode(scheme)),
                                        isSelected: model.draft.selectedPreset == preset) {
                        model.select(preset)
                        model.save()
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("Color themes"))
        }
        .settingsAnchor(YardletSetting.accent.id)
    }

    static func palette(for preset: YardletAccentPreference, in mode: ThemeMode) -> DesignPalette {
        if let named = preset.designPalette(in: mode) { return named }
        if YardletAccentPreference.newDesignCases.contains(preset) {
            let own: ThemeMode = mode == .light ? .dark : .light
            if let named = preset.designPalette(in: own) { return named }
        }
        let colors = preset.colors(in: mode), standard = DesignPalette.standard(in: mode)
        let accent = colors.accent ?? standard.accent
        guard let background = colors.background, let text = colors.text else {
            var palette = standard
            palette.accent = accent
            return palette
        }
        return DesignPalette(background: background, text: text, accent: accent)
    }
}

private struct SettingsThemeSwatch: View {
    let preset: YardletAccentPreference
    let palette: DesignPalette
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 6) {
                preview
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isSelected ? ParityTheme.accent : isHovering ? ParityTheme.strongSeparator : .clear,
                                          lineWidth: isSelected ? 2 : 1)
                    }
                Text(preset.title)
                    .font(.parity(.caption, weight: isSelected ? .semibold : .regular, scale: 1))
                    .foregroundStyle(isSelected ? ParityTheme.text : ParityTheme.text2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return HStack(spacing: 0) {
            color(palette.side).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(color(palette.ink).opacity(0.75)).frame(width: 22, height: 3)
                Capsule().fill(color(palette.sub).opacity(0.6)).frame(width: 30, height: 3)
                Spacer(minLength: 0)
                Capsule().fill(color(palette.accent)).frame(width: 16, height: 7)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color(palette.main))
        }
        .frame(height: DesignSettingsMetrics.swatchHeight)
        .clipShape(shape)
        .overlay { shape.strokeBorder(ParityTheme.strongSeparator, lineWidth: 0.75) }
        .accessibilityHidden(true)
    }

    private func color(_ rgb: ThemeRGB) -> Color {
        Color(.sRGB, red: Double(rgb.value >> 16 & 0xFF) / 255, green: Double(rgb.value >> 8 & 0xFF) / 255,
              blue: Double(rgb.value & 0xFF) / 255)
    }
}
