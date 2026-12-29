import SwiftUI

struct SettingsWindowGroup<Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder let content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous)
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            if let title {
                Text(title)
                    .font(.parity(.control, weight: .semibold, scale: 1))
                    .foregroundStyle(ParityTheme.text)
                    .padding(.leading, 2)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, ParitySpace.s16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ParityTheme.card, in: shape)
                .overlay { if contrast == .increased { shape.strokeBorder(ParityTheme.separator, lineWidth: 1) } }
            if let note {
                Text(note)
                    .font(.parity(.caption, scale: 1))
                    .foregroundStyle(ParityTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
            }
        }
    }
}

struct SettingsWindowWords: View {
    let title: String
    var detail: String?
    var notes: [String] = []
    var isProblem = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.parity(.control, weight: .medium, scale: 1))
                .foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.parity(.caption, scale: 1))
                    .foregroundStyle(ParityTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(notes.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.parity(.caption, scale: 1))
                    .foregroundStyle(isProblem ? ParityTheme.statusBad : ParityTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsWindowRow<Words: View, Control: View>: View {
    @ViewBuilder let words: Words
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .center, spacing: ParitySpace.s12) {
            words
            Spacer(minLength: ParitySpace.s16)
            HStack(spacing: ParitySpace.s8) { control }
                .buttonStyle(DesignButtonStyle(kind: .secondary, height: DesignMetrics.small))
        }
        .padding(.vertical, SettingsWindowMetrics.rowVerticalPadding)
        .frame(minHeight: DesignMetrics.settingsRow)
    }
}

struct SettingsChoice<Value: Hashable, Legacy: View>: View {
    let label: String
    let options: [Value]
    @Binding var selection: Value
    var prefersSegments = false
    let title: (Value) -> String
    @ViewBuilder let legacy: () -> Legacy
    @Environment(\.settingsWindowStyle) private var isWindowStyle

    var body: some View {
        if !isWindowStyle {
            legacy()
        } else if prefersSegments, options.count <= 3 {
            DesignSegments(label: label, options: options, selection: $selection, title: title)
        } else {
            DesignChoice(label: label, options: options, selection: $selection, title: title)
        }
    }
}
