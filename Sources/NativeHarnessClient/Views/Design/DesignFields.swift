import SwiftUI

struct DesignField: View {
    enum Kind { case standard, search, secure }

    let label: String
    @Binding var text: String
    var prompt: String?
    var kind: Kind = .standard
    var key: String?
    var error: String?
    var focus: FocusState<Bool>.Binding?

    @FocusState private var ownFocus: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var focused: FocusState<Bool>.Binding { focus ?? $ownFocus }
    private var isFocused: Bool { focused.wrappedValue }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: kind == .search ? DesignMetrics.button * interfaceScale / 2 : ParityRadius.row,
                         style: kind == .search ? .circular : .continuous)
    }

    private var fill: Color {
        if colorScheme == .dark { return ParityTheme.hoverFill }
        return ParityTheme.raised.opacity(kind == .search ? 0.62 : 1)
    }

    private var border: Color {
        if error != nil { return ParityTheme.statusBad }
        if isFocused { return ParityTheme.text.opacity(contrast == .increased ? 0.9 : 0.42) }
        return isHovering && isEnabled ? ParityTheme.strongSeparator : ParityTheme.separator
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                if kind == .search {
                    Image(systemName: "magnifyingglass")
                        .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                        .accessibilityHidden(true)
                }
                input
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .focused(focused)
                    .accessibilityLabel(label)
                    .accessibilityHint(error ?? "")
                if let key, text.isEmpty {
                    Text(key)
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                if kind == .search, !text.isEmpty { clearButton }
            }
            .font(.parity(.control, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text)
            .padding(.horizontal, DesignFieldMetrics.side)
            .frame(height: DesignMetrics.button * interfaceScale)
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(border, lineWidth: isFocused || error != nil || contrast == .increased
                                   ? DesignFieldMetrics.focusedBorder : DesignFieldMetrics.border)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onTapGesture { focused.wrappedValue = true }
            .onHover { isHovering = $0 }
            .opacity(isEnabled ? 1 : 0.5)
            .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: isFocused)

            if let error {
                Text(error)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
            }
        }
    }

    @ViewBuilder
    private var input: some View {
        let prompt = Text(prompt ?? label).foregroundStyle(ParityTheme.text2)
        if kind == .secure {
            SecureField(label, text: $text, prompt: prompt)
        } else {
            TextField(label, text: $text, prompt: prompt)
        }
    }

    private var clearButton: some View {
        Button {
            text = ""
            focused.wrappedValue = true
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .frame(width: 20, height: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(L10n.string("Clear search"))
        .help(L10n.string("Clear search"))
    }
}

extension TextField where Label == Text {
    init(designPrompt title: String, text: Binding<String>, axis: Axis = .horizontal) {
        if NewDesign.isOn {
            self.init(title, text: text, prompt: Text(title).foregroundStyle(ParityTheme.text2), axis: axis)
        } else {
            self.init(title, text: text, axis: axis)
        }
    }
}

extension Text {
    var designPrompt: Text { NewDesign.isOn ? foregroundStyle(ParityTheme.text2) : self }
}

extension SecureField where Label == Text {
    init(designPrompt title: String, text: Binding<String>) {
        if NewDesign.isOn {
            self.init(title, text: text, prompt: Text(title).foregroundStyle(ParityTheme.text2))
        } else {
            self.init(title, text: text)
        }
    }
}
